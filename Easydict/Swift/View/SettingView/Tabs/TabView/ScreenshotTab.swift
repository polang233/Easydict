import Defaults
import SFSafeSymbols
import SwiftUI

enum CaptureDisplay: String, Defaults.Serializable {
    case overlay
    case window
    case both
}

extension Defaults.Keys {
    static let captureExtractionModel = captureKey("extractionModel", default: "")
    static let captureTranslationService = captureKey("translationService", default: ServiceType.apple.rawValue)
    static let captureDisplay = Key<CaptureDisplay>(
        "personal_capture_display", default: Defaults[captureKey("preview", default: true)] ? .overlay : .window
    )
    static let captureShowTranslation = captureKey("translation", default: true)
    static let captureArchive = captureKey("archive", default: true)
    static let captureDirectory = captureKey(
        "directory",
        default: URL.picturesDirectory.appendingPathComponent("Easydict/Screenshots", isDirectory: true).path
    )

    /// Defaults observes key paths. Preserve legacy values, but never observe a dotted key.
    private static func captureKey<Value: Defaults.Serializable>(_ name: String, default fallback: Value) -> Key<Value> {
        let key = "personal_capture_" + name
        let suite = UserDefaults.standard
        if suite.object(forKey: key) == nil, let legacy = suite.object(forKey: "personal.capture." + name) as? Value {
            suite.set(legacy, forKey: key)
        }
        return Key<Value>(key, default: fallback)
    }
}

struct ScreenshotTab: View {
    @Default(.captureTranslationService) private var translationService
    @Default(.captureExtractionModel) private var extractionModel
    @State private var visionModels: [String] = []
    @State private var modelError = ""
    @State private var refreshID: UUID?
    @Default(.shortcutSelectTranslateWindowType) private var windowType
    @State private var services: [QueryService] = []
    @Default(.captureDisplay) private var display
    private var preview: Bool { display != .window }
    @Default(.captureShowTranslation) private var translated
    @Default(.captureArchive) private var archive
    @Default(.captureDirectory) private var directory

    var body: some View {
        Form {
            Section {
                Picker("capture.display.mode", selection: $display) {
                    Text("capture.display.overlay").tag(CaptureDisplay.overlay)
                    Text("capture.display.window").tag(CaptureDisplay.window)
                    Text("capture.display.both").tag(CaptureDisplay.both)
                }
                Toggle("personal.capture.translated", isOn: $translated)
                    .disabled(!preview)
            } header: {
                Label("personal.capture.display", systemSymbol: .viewfinder)
            } footer: {
                switch display {
                case .overlay: Text("capture.display.overlay.detail")
                case .window: Text("capture.display.window.detail")
                case .both: Text("capture.display.both.detail")
                }
            }
            Section {
                Picker("capture.translation.engine", selection: $translationService) {
                    Text("capture.follow").tag("")
                    ForEach(services, id: \.serviceTypeWithUniqueID) { service in
                        Text(verbatim: service.name()).tag(service.serviceTypeWithUniqueID)
                    }
                }
                .disabled(!preview)
            } footer: {
                Text("capture.follow.detail")
            }
            Section {
                OCRServicePicker()
            }
            Section {
                HStack {
                    Picker("capture.extract.engine", selection: $extractionModel) {
                        Text("capture.extract.off").tag("")
                        ForEach(visionModels, id: \.self) { model in Text(verbatim: model).tag(model) }
                        if !extractionModel.isEmpty, !visionModels.contains(extractionModel) {
                            Text(verbatim: extractionModel).tag(extractionModel)
                        }
                    }
                    Button { refreshID = UUID() } label: { Image(systemSymbol: .arrowClockwise) }
                        .accessibilityLabel(Text("capture.ocr.refresh"))
                        .help("capture.ocr.refresh")
                }
                .disabled(!preview)
            } footer: {
                if PaddleOCR.matches(extractionModel) {
                    Text("capture.paddle.detail")
                } else {
                    Text("capture.extract.detail")
                }
                if !modelError.isEmpty { Text(verbatim: modelError).foregroundStyle(.secondary) }
            }
            Section {
                Toggle("personal.capture.save", isOn: $archive)
                LabeledContent("personal.capture.folder") {
                    Text(verbatim: (directory as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(directory)
                    Button("personal.capture.choose") { chooseDirectory() }
                }
                .disabled(!archive)
            } header: {
                Label("personal.capture.archive", systemSymbol: .folder)
            } footer: {
                Text("personal.capture.footer")
            }
        }
        .formStyle(.grouped)
        .task(id: refreshID) {
            guard refreshID != nil else { return }
            do {
                visionModels = try await LMStudioService().localVisionModels()
                modelError = visionModels.isEmpty ? String(localized: "capture.extract.empty") : ""
            } catch {
                guard !Task.isCancelled else { return }
                visionModels = []
                modelError = String(localized: "capture.extract.unavailable")
            }
        }
        .onAppear {
            refreshServices()
        }
        .onChange(of: windowType) { _ in refreshServices() }
        .onReceive(NotificationCenter.default.publisher(for: .serviceHasUpdated)) { _ in refreshServices() }
    }

    private func refreshServices() {
        services = ScreenshotPreview.translationServices(windowType)
        if !services.contains(where: { $0.serviceTypeWithUniqueID == translationService }), !translationService.isEmpty {
            translationService = ServiceType.apple.rawValue
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            directory = url.path
        }
    }
}

extension QueryService {
    var serviceTypeWithUniqueID: String { serviceTypeWithUniqueIdentifier() }
}
