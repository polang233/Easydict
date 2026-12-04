// On-demand local OCR for the screenshot preview.

import AppKit
import Darwin
import Defaults

// MARK: - Local model service

/// GGUF vision weights paired with the projector in the same LM Studio repository.
struct InstalledVisionModel: Identifiable {
    let id: String
    let projector: String
    var name: String { URL(fileURLWithPath: id).deletingPathExtension().lastPathComponent }

    static func available() -> [Self] {
        let fm = FileManager.default
        let library = fm.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio/models")
        func entries(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        var models: [Self] = []
        for author in entries(library) where author.hasDirectoryPath {
            for repo in entries(author) where repo.hasDirectoryPath {
                let weights = entries(repo).filter { $0.pathExtension.lowercased() == "gguf" }
                let projectors = weights.filter { $0.lastPathComponent.lowercased().contains("mmproj") }
                guard projectors.count == 1, let projector = projectors.first else { continue }
                let prefix = "models/\(author.lastPathComponent)/\(repo.lastPathComponent)/"
                for file in weights where file != projector {
                    models.append(Self(id: prefix + file.lastPathComponent, projector: prefix + projector.lastPathComponent))
                }
            }
        }
        return models.sorted { $0.id < $1.id }
    }

    static let previousXiaomiID = "models/prithivMLmods/Xiaomi-OCR-0-GGUF/Xiaomi-OCR-0.Q6_K.gguf"
}

actor XiaomiScreenshotOCR {
    static let shared = XiaomiScreenshotOCR()

    enum Mode: Sendable {
        case text
        case markdownTable

        fileprivate var prompt: String {
            switch self {
            case .text: return "Extract the text in the image."
            case .markdownTable: return "Extract the table as a Markdown table. Preserve every cell exactly."
            }
        }
    }

    private var busy = false

    private init() {}

    /// Runs one private server for this PNG. Cancelling the calling task releases the server.
    /// Concurrent requests fail with a busy status until the previous child has exited.
    func recognize(pngData: Data, mode: Mode) async throws -> String {
        try Task.checkCancellation()
        guard !busy else { throw OCRFailure.busy }
        guard !pngData.isEmpty else { throw OCRFailure.image }
        busy = true
        defer { busy = false }

        let selected = Defaults[.captureExtractionEngine]
        guard let model = InstalledVisionModel.available().first(where: { $0.id == selected }) else { throw OCRFailure.model }
        return try await LocalModelServer.perform(modelPath: model.id, projectorPath: model.projector) { server, session in
            try await server.recognize(pngData, mode: mode, session: session)
        }
    }
}

private struct LocalModelServer {
    static func perform<T>(modelPath: String, projectorPath: String,
                           body: (Self, URLSession) async throws -> T) async throws -> T {
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio")
        for executable in try executables(in: root) {
            try Task.checkCancellation()
            let server = try Self(root: root, executable: executable, modelPath: modelPath, projectorPath: projectorPath)
            do {
                return try await server.run(body)
            } catch OCRFailure.startup { continue }
        }
        try Task.checkCancellation()
        throw OCRFailure.startup
    }

    private func run<T>(_ body: (Self, URLSession) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { try process.run() } catch { throw OCRFailure.startup }
        let onQuit = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                                            object: nil, queue: nil) { _ in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        defer { NotificationCenter.default.removeObserver(onQuit) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 240
        let session = URLSession(configuration: configuration, delegate: LocalOnlyDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let result: Result<T, Error>
        do {
            try await waitUntilReady(session)
            result = .success(try await body(self, session))
        } catch { result = .failure(error) }
        await stop()
        try Task.checkCancellation()
        return try result.get()
    }

    let process = Process()
    private let modelID = UUID().uuidString
    private let apiKey = UUID().uuidString
    private let baseURL: URL

    static func executables(in root: URL) throws -> [URL] {
        let files = FileManager.default
        let directory = root.appendingPathComponent("extensions/backends")
        let installed = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles)
        let candidates = (installed ?? []).compactMap { folder -> (version: String, executable: URL)? in
            let name = folder.lastPathComponent
            guard name.hasPrefix("llama.cpp-mac-arm64-"),
                  let version = name.split(separator: "-").last,
                  version.range(of: #"^[0-9]+(\.[0-9]+)+$"#, options: .regularExpression) != nil else { return nil }
            let executable = folder.appendingPathComponent("llama-server")
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: executable.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                  files.isExecutableFile(atPath: executable.path) else { return nil }
            return (String(version), executable)
        }.sorted {
            let order = $0.version.compare($1.version, options: .numeric)
            return order == .orderedSame ? $0.executable.path < $1.executable.path : order == .orderedDescending
        }
        guard !candidates.isEmpty else { throw OCRFailure.runtime }
        return candidates.map(\.executable)
    }

    init(root: URL, executable: URL, modelPath: String, projectorPath: String) throws {
        let files = FileManager.default
        let model = root.appendingPathComponent(modelPath)
        let projector = root.appendingPathComponent(projectorPath)
        guard files.isReadableFile(atPath: model.path), files.isReadableFile(atPath: projector.path) else { throw OCRFailure.model }
        let port = try Self.loopbackPort()
        guard let url = URL(string: "http://127.0.0.1:\(port)") else { throw OCRFailure.startup }
        baseURL = url
        process.executableURL = executable
        process.arguments = ["-m", model.path, "--mmproj", projector.path, "-c", "8192", "-np", "1",
                             "--jinja", "--reasoning", "off", "--no-cache-prompt", "--cache-ram", "0",
                             "--host", "127.0.0.1", "--port", String(port), "--alias", modelID, "--no-webui"]
        var environment = ProcessInfo.processInfo.environment
        environment["LLAMA_API_KEY"] = apiKey
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    private static func loopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw OCRFailure.startup }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        }
        guard bound else { throw OCRFailure.startup }
        return UInt16(bigEndian: address.sin_port)
    }

    func recognize(_ png: Data, mode: XiaomiScreenshotOCR.Mode, session: URLSession) async throws -> String {
        let content: [[String: Any]] = [
            ["type": "image_url", "image_url": ["url": "data:image/png;base64," + png.base64EncodedString()]],
            ["type": "text", "text": mode.prompt],
        ]
        return try Self.output(try await complete(content: content, session: session), mode: mode)
    }

    func complete(content: [[String: Any]], session: URLSession) async throws -> String {
        let body: [String: Any] = [
            "model": modelID, "messages": [["role": "user", "content": content]],
            "temperature": 0, "seed": 42, "max_tokens": 2048, "stream": false, "cache_prompt": false,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        var post = request("v1/chat/completions", timeout: 240)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: post)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let completion = try? JSONDecoder().decode(Completion.self, from: data),
              let choice = completion.choices.first else { throw OCRFailure.request }
        guard choice.finish_reason != "length" else { throw OCRFailure.truncated }
        guard choice.finish_reason == "stop" else { throw OCRFailure.request }
        let text = choice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OCRFailure.empty }
        return text
    }

    private func request(_ path: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization")
        return request
    }

    private func waitUntilReady(_ session: URLSession) async throws {
        let deadline = ContinuousClock.now + .seconds(100)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard process.isRunning else { throw OCRFailure.startup }
            // Verify this child's random model alias before sending any screenshot to the port.
            if let (data, response) = try? await session.data(for: request("v1/models", timeout: 1)),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                struct Models: Decodable {
                    struct Model: Decodable { let id: String }
                    let data: [Model]
                }
                guard let models = try? JSONDecoder().decode(Models.self, from: data),
                      models.data.contains(where: { $0.id == modelID }) else { throw OCRFailure.startup }
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw OCRFailure.startup
    }

    /// Keep the service busy through shutdown, including when the caller has already cancelled.
    func stop() async {
        await Task.detached {
            guard process.isRunning else { return }
            process.terminate()
            let deadline = ContinuousClock.now + .seconds(2)
            while process.isRunning && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(25))
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }.value
    }

    private struct Completion: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
            let finish_reason: String
        }
        let choices: [Choice]
    }

    private static func output(_ raw: String, mode: XiaomiScreenshotOCR.Mode) throws -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OCRFailure.empty }
        guard mode == .markdownTable else { return text }
        if text.hasPrefix("<md>"), text.hasSuffix("</md>") {
            text = String(text.dropFirst(4).dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var rows = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        if rows.first?.hasPrefix("```") == true, rows.last == "```", rows.count >= 2 {
            rows.removeLast()
            rows.removeFirst()
        }
        let separator = #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#
        guard rows.count >= 2, rows[0].contains("|"), rows[1].contains("|"),
              rows[1].range(of: separator, options: .regularExpression) != nil,
              rows.allSatisfy({ $0.contains("|") }) else { throw OCRFailure.table }
        return rows.joined(separator: "\n")
    }
}

private final class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum OCRFailure: LocalizedError {
    case busy, runtime, model, startup, request, image, empty, table, truncated

    var errorDescription: String? {
        switch self {
        case .busy: return String(localized: "preview.xiaomi.busy", defaultValue: "Xiaomi OCR is processing another screenshot.")
        case .runtime: return String(localized: "preview.xiaomi.runtime_missing", defaultValue: "LM Studio llama-server was not found.")
        case .model: return String(localized: "preview.xiaomi.model_missing", defaultValue: "The Xiaomi OCR Q6_K model or projector was not found.")
        case .startup: return String(localized: "preview.xiaomi.startup_failed", defaultValue: "Xiaomi OCR could not start.")
        case .request: return String(localized: "preview.xiaomi.request_failed", defaultValue: "Xiaomi OCR recognition failed.")
        case .image: return String(localized: "preview.xiaomi.image_failed", defaultValue: "Could not read the screenshot.")
        case .empty: return String(localized: "preview.xiaomi.empty", defaultValue: "No text recognized.")
        case .table: return String(localized: "preview.xiaomi.invalid_table", defaultValue: "No complete Markdown table recognized.")
        case .truncated: return String(localized: "preview.xiaomi.truncated", defaultValue: "The result exceeded the output limit.")
        }
    }
}

// MARK: - Screenshot toolbar

@MainActor
final class XiaomiScreenshotOCRButton: NSButton {
    private let screenshot: NSImage
    private let onStatus: (String) -> Void
    private var task: Task<Void, Never>?

    init(image: NSImage, onStatus: @escaping (String) -> Void) {
        screenshot = image
        self.onStatus = onStatus
        super.init(frame: .zero)
        title = String(localized: "preview.xiaomi.button", defaultValue: "Xiaomi OCR")
        bezelStyle = .accessoryBarAction
        showsBorderOnlyWhileMouseInside = true
        font = .systemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(showActions)
    }

    required init?(coder: NSCoder) { nil }
    deinit { task?.cancel() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Call when dismissing or replacing the preview, including when its panel is only ordered out.
    func cancel() {
        task?.cancel()
        task = nil
    }

    @objc private func showActions() {
        let menu = NSMenu()
        if task == nil {
            menu.addItem(withTitle: String(localized: "preview.xiaomi.text", defaultValue: "Extract and Copy Text"),
                         action: #selector(copyText), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "preview.xiaomi.table", defaultValue: "Copy Markdown Table"),
                         action: #selector(copyTable), keyEquivalent: "").target = self
        } else {
            menu.addItem(withTitle: NSLocalizedString("cancel", comment: ""), action: #selector(cancelFromMenu),
                         keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }

    @objc private func cancelFromMenu() {
        cancel()
        onStatus("")
    }

    @objc private func copyText() { start(.text) }
    @objc private func copyTable() { start(.markdownTable) }

    private func start(_ mode: XiaomiScreenshotOCR.Mode) {
        guard task == nil else { return }
        guard let png = screenshot.pngData() else {
            onStatus(OCRFailure.image.localizedDescription)
            return
        }
        task = Task { [weak self] in
            let status: String
            do {
                let output = try await XiaomiScreenshotOCR.shared.recognize(pngData: png, mode: mode)
                try Task.checkCancellation()
                guard self != nil else { return }
                let board = NSPasteboard.general
                board.clearContents()
                status = board.setString(output, forType: .string)
                    ? NSLocalizedString("preview_copied", comment: "") : NSLocalizedString("preview_copy_error", comment: "")
            } catch {
                guard !Task.isCancelled else { return }
                status = error.localizedDescription
            }
            self?.task = nil
            self?.onStatus(status)
        }
        onStatus(String(localized: "preview.xiaomi.working", defaultValue: "Xiaomi OCR is recognizing the screenshot…"))
    }
}
