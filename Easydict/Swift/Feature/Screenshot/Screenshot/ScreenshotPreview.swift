// Screenshot translation preview and original-image archive.

import AppKit
import Combine
import Defaults
import SFSafeSymbols
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class ScreenshotPreview: NSObject, ObservableObject {
    private static var imagePanel: NSPanel?
    private static var controlPanel: NSPanel?
    private static var current: ScreenshotPreview?

    let image: NSImage
    @Published var showTranslation = Defaults[.captureShowTranslation] && Defaults[.autoQueryOCRText]
    @Published var archive: URL?
    @Published var extractionStatus = ""
    @Published var archiveFailed = false
    @Published fileprivate var usedFastOCR = false
    @Published var status = NSLocalizedString("preview_wait", comment: "")
    @Published fileprivate var regions: [TranslatedRegion] = []
    @Published fileprivate var serviceTitle = NSLocalizedString("capture.translate", comment: "")
    @Published fileprivate var recognizedText = ""
    fileprivate var openQuery: ((String) -> Void)?
    private var detector: DetectManager?
    private var recognitionFailed = false
    fileprivate var serviceIDs: [String] = []
    fileprivate var selectedID: String?
    private var initialRecognition: (lines: [EZRecognizedTextObservation], text: String, source: Language, target: Language)?
    fileprivate var usingPaddle = false
    fileprivate var canRelocate: Bool { initialRecognition != nil && !serviceIDs.isEmpty }
    private var cached: [String: [TranslatedRegion]] = [:]
    private var translateWith: ((String) async throws -> [TranslatedRegion])?
    private var task: Task<Void, Never>?
    fileprivate var extractionTask: Task<Void, Never>?

    private init(image: NSImage) {
        self.image = image
    }

    @objc static func hideForCapture() {
        controlPanel?.orderOut(nil)
        imagePanel?.orderOut(nil)
        current?.detector?.cancelOCR()
        current?.task?.cancel()
        current?.extractionTask?.cancel()
        current = nil
        controlPanel?.contentView = nil
        imagePanel?.contentView = nil
    }

    /// Returns true when this preview owns OCR and the query window should stay closed.
    @objc(handleCapture:frame:visibleFrame:openQuery:)
    static func handleCapture(
        _ image: NSImage, frame: CGRect, visibleFrame: CGRect, openQuery: @escaping (String) -> Void
    ) -> Bool {
        hideForCapture()
        let preview = ScreenshotPreview(image: image)
        let display = Defaults[.captureDisplay]
        let showsPreview = display != .window
        if Defaults[.captureArchive] {
            preview.archiveOriginal(in: URL(fileURLWithPath: Defaults[.captureDirectory], isDirectory: true),
                                    showsPreview: showsPreview)
        }
        guard showsPreview else { return false }
        if display == .overlay { preview.openQuery = openQuery }
        current = preview

        let imagePanel = self.imagePanel ?? makePanel()
        imagePanel.hasShadow = false
        imagePanel.contentView = NSHostingView(rootView: ScreenshotPreviewImage(preview: preview))
        imagePanel.setFrame(frame, display: true)
        self.imagePanel = imagePanel

        let controls = self.controlPanel ?? makePanel()
        controls.backgroundColor = .clear
        controls.isOpaque = false
        let toolbar = ScreenshotControls(preview: preview)
        controls.contentView = toolbar
        toolbar.resizePanel = { [weak controls] size in
            let width = min(size.width, visibleFrame.width)
            let height = min(size.height, visibleFrame.height)
            let x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width)
            let preferredY = frame.maxY + 5 + height <= visibleFrame.maxY
                ? frame.maxY + 5 : frame.minY - 5 - height
            let y = min(max(preferredY, visibleFrame.minY), visibleFrame.maxY - height)
            controls?.setFrame(CGRect(x: x, y: y, width: width, height: height), display: true)
            controls?.invalidateShadow()
        }
        toolbar.updateSize()
        self.controlPanel = controls
        imagePanel.orderFrontRegardless()
        controls.orderFrontRegardless()
        guard display == .overlay else { return false }
        preview.recognize()
        return true
    }

    fileprivate func recognize() {
        let retry = usedFastOCR
        if retry {
            selectedID = nil
            serviceIDs = []
            translateWith = nil
            regions = []
        }
        detector?.cancelOCR()
        task?.cancel()
        recognitionFailed = false
        usedFastOCR = false
        status = NSLocalizedString("preview_wait", comment: "")
        let model = QueryModel()
        model.actionType = .ocrQuery
        model.ocrImage = image
        model.userSourceLanguage = Defaults[.queryFromLanguage]
        model.userTargetLanguage = Defaults[.queryToLanguage]
        let manager = DetectManager(model: model)
        detector = manager
        let service = retry ? AppleService() : manager.ocrService
        manager.ocrAndDetectText(using: service, progress: { _ in }) { [weak self] result, error in
            guard let self, Self.current === self else { return }
            self.detector = nil
            if let error {
                self.recognitionFailed = true
                self.usedFastOCR = retry
                self.status = error.localizedDescription
            } else if Defaults[.autoCopyOCRText], !result.inputText.isEmpty {
                result.inputText.copyToPasteboard()
            }
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        // Pinned query windows use the Core Graphics utility level.
        panel.level = NSWindow.Level(rawValue: max(NSWindow.Level.modalPanel.rawValue, Int(CGWindowLevelForKey(.utilityWindow))) + 1)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        return panel
    }

    private func archiveOriginal(in directory: URL, showsPreview: Bool) {
        func reportFailure() {
            archiveFailed = true
            if !showsPreview { EZToast.showText(NSLocalizedString("preview_archive_error", comment: "")) }
        }
        guard let source = image.toCGImage() else {
            reportFailure()
            return
        }
        Task {
            do {
                archive = try await Task.detached(priority: .utility) {
                    let data = NSMutableData()
                    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
                    else { throw CocoaError(.fileWriteUnknown) }
                    CGImageDestinationAddImage(destination, source, nil)
                    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                    let fm = FileManager.default
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    let time = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                    let file = directory.appendingPathComponent("\(time)-\(UUID().uuidString).png")
                    try (data as Data).write(to: file, options: .atomic)
                    return file
                }.value
            } catch {
                reportFailure()
            }
        }
    }

    static func translationServices(_ window: EZWindowType) -> [QueryService] {
        var services = LocalStorage.shared().enabledServices(window).filter {
            $0.supportedQueryType().contains(.translation) && ![.polishing, .summary].contains($0.serviceType())
        }
        // Keep the local default available even when the separate query window has a custom list.
        if !services.contains(where: { $0.serviceType() == .apple }) {
            services.append(AppleService())
        }
        return services
    }

    fileprivate func setTranslationVisible(_ visible: Bool) {
        showTranslation = visible
        if !visible {
            task?.cancel()
            task = nil
            if selectedID != nil { status = "" }
        } else if let selectedID {
            selectService(selectedID)
        }
    }

    fileprivate func selectService(_ id: String) {
        guard serviceIDs.contains(id), let translateWith else { return }
        task?.cancel()
        if extractionTask == nil { extractionStatus = "" }
        selectedID = id
        serviceTitle = QueryServiceFactory.shared.metadata(withTypeId: id)?.title ?? id
        if let regions = cached[id] {
            self.regions = regions
            status = ""
            showTranslation = true
            return
        }
        regions = []
        status = NSLocalizedString("preview_translating", comment: "")
        task = Task {
            do {
                let translated = try await translateWith(id)
                try Task.checkCancellation()
                let firstTranslation = cached.isEmpty
                cached[id] = translated
                regions = translated
                status = ""
                if firstTranslation, openQuery != nil, Defaults[.autoCopyFirstTranslatedText] {
                    translated.map(\.copyText).joined(separator: "\n").copyToPasteboard()
                }
            } catch {
                guard !Task.isCancelled else { return }
                regions = []
                status = error.localizedDescription
            }
        }
    }

    static func receive(
        _ image: NSImage, lines: [EZRecognizedTextObservation], text: String, source: Language, target: Language,
        usedFastOCR: Bool = false
    ) {
        guard let preview = current, image === preview.image else { return }
        guard !preview.recognitionFailed else { return }
        preview.usedFastOCR = usedFastOCR
        preview.initialRecognition = (lines, text, source, target)
        preview.usingPaddle = false
        preview.render(lines: lines, text: text, source: source, target: target)
    }

    /// Keep the original OCR so the user can revert a manual recognition without capturing again.
    fileprivate func relocate(_ lines: [EZRecognizedTextObservation]?) {
        guard let original = initialRecognition, Self.current === self else { return }
        usingPaddle = lines != nil
        extractionStatus = ""
        render(lines: lines ?? original.lines, text: lines?.simpleMergedText ?? original.text,
               source: original.source, target: original.target, preferredID: selectedID)
    }

    private func render(
        lines: [EZRecognizedTextObservation], text: String, source: Language, target: Language, preferredID: String? = nil
    ) {
        task?.cancel()
        recognizedText = text
        cached = [:]
        regions = []
        translateWith = nil
        serviceIDs = []
        selectedID = nil
        serviceTitle = NSLocalizedString("capture.translate", comment: "")
        guard !lines.isEmpty else {
            status = NSLocalizedString(text.isEmpty ? "preview_empty" : "capture.no.positions", comment: "")
            return
        }
        guard source != .auto, target != .auto else {
            status = NSLocalizedString("capture.unknown.languages", comment: "")
            return
        }
        let window = Defaults[.shortcutSelectTranslateWindowType]
        let configured = Defaults[.captureTranslationService]
        // With Apple selected, defer creating other providers until the service menu opens.
        let appleOnly = configured == ServiceType.apple.rawValue && (preferredID == nil || preferredID == configured)
        let services = appleOnly ? [] : Self.translationServices(window)
        let ids = appleOnly ? [configured] : services.map(\.serviceTypeWithUniqueID)
        guard !ids.isEmpty else {
            status = NSLocalizedString("capture.no.services", comment: "")
            return
        }
        serviceIDs = ids
        translateWith = { [weak self, image] id in
            guard let service = QueryServiceFactory.shared.service(withTypeId: id) else {
                throw QueryError(type: .parameter, message: NSLocalizedString("capture.no.services", comment: ""))
            }
            try Task.checkCancellation()
            let samples = ScreenshotColorSampler(image: image)
            let separator = source.requiresWordSpacing ? " " : ""
            let chinese = target == .simplifiedChinese || target == .traditionalChinese
            let options = PreviewTextBlock.Options(separator: separator,
                                                   leftToRight: source.localeLanguage.characterDirection == .leftToRight,
                                                   targetChinese: chinese && source == .english)
            let blocks = PreviewTextBlock.layout(lines, size: image.size, options: options, samples: samples)
            guard !blocks.isEmpty else {
                throw QueryError(type: .api, message: NSLocalizedString("preview_empty", comment: ""))
            }
            self?.recognizedText = PreviewTextBlock.correctedText(text, blocks: blocks)
            (service as? AppleService)?.reuseSessionForCapture = true
            service.windowType = window
            service.queryType = .translation
            service.queryModel.actionType = .ocrQuery
            service.queryModel.userSourceLanguage = source
            service.queryModel.userTargetLanguage = target
            return try await Self.translateBlocks(blocks, using: service, samples: samples, size: image.size,
                                                  languages: (source, target))
        }
        let first = configured.isEmpty ? services.first { service in
            service.queryModel.inputText = text
            service.queryModel.userSourceLanguage = source
            return service.enabledQuery && service.enabledAutoQuery
        } : nil
        let configuredID = ids.contains(configured) ? configured : ServiceType.apple.rawValue
        let chosen = preferredID ?? (configured.isEmpty ? first?.serviceTypeWithUniqueID : configuredID)
        guard let chosen, ids.contains(chosen) else {
            status = NSLocalizedString("capture.choose.service", comment: "")
            return
        }
        selectedID = chosen
        serviceTitle = QueryServiceFactory.shared.metadata(withTypeId: chosen)?.title ?? chosen
        if showTranslation {
            selectService(chosen)
        } else {
            status = ""
        }
    }

    private static func translateBlocks(
        _ blocks: [PreviewTextBlock], using service: QueryService, samples: ScreenshotColorSampler?,
        size: CGSize, languages: (source: Language, target: Language)
    ) async throws -> [TranslatedRegion] {
        let (source, target) = languages
        let separator = source.requiresWordSpacing ? " " : ""
        let apple = service.serviceType() == .apple
        let toChinese = apple && source == .english && target == .simplifiedChinese
        let toEnglish = apple && target == .english && (source == .simplifiedChinese || source == .traditionalChinese)
        var answers: [String: String] = [:]
        func translate(_ input: String) async throws -> String {
            try Task.checkCancellation()
            if let answer = answers[input] { return answer }
            service.queryModel.inputText = input
            service.resetServiceResult()
            let result = try await service.translate(input, from: source, to: target, enablePrehandle: true)
            if let error = result.error { throw error }
            guard let answer = result.translatedText, !answer.isEmpty else {
                throw QueryError(type: .api, message: NSLocalizedString("capture.no.result", comment: ""))
            }
            answers[input] = answer
            return answer
        }
        var output: [TranslatedRegion] = []
        var index = 0
        while index < blocks.count {
            try Task.checkCancellation()
            let block = blocks[index]
            if apple, let samples,
               let sentence = PreviewSentence(blocks[index...]),
               let answer = try? await translate(sentence.input),
               let regions = sentence.resolve(answer, samples: samples, size: size) {
                output += regions
                index += sentence.pieces.count
                continue
            }
            index += 1
            if block.sources.first?.symbol == true { continue }
            let label = toChinese ? block.simplifiedChineseLabel : (toEnglish ? block.compactEnglishLabel : nil)
            let answer: String
            if block.preserve {
                answer = block.text
            } else if let label {
                answer = label
            } else {
                let translated = try await translate(block.text)
                answer = target == .english && apple
                    ? block.readableEnglish(translated) : translated
            }
            let runs = block.preserve ? [] : block.colorRuns(samples: samples, size: size, separator: separator)
            let base = runs.max(by: { $0.text.count < $1.text.count })?.color ?? NSColor.black
            let styled = NSMutableAttributedString(string: answer, attributes: [.foregroundColor: base])
            for run in runs where label == nil && run.color != base {
                if let phrase = try? await translate(run.text) {
                    TranslatedRegion.tintMatches(of: phrase, in: styled, color: run.color)
                }
            }
            try Task.checkCancellation()
            output.append(TranslatedRegion(block: block, translation: styled, samples: samples))
        }
        return output
    }
}

private final class PreviewPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class PreviewButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Native controls receive the first click even when the browser remains active.
private final class ScreenshotControls: NSVisualEffectView {
    let preview: ScreenshotPreview
    var resizePanel: ((CGSize) -> Void)?
    private var observations = Set<AnyCancellable>()
    private let row = NSStackView()
    private let folder = PreviewButton()
    private let status = NSTextField(labelWithString: "")

    init(preview: ScreenshotPreview) {
        self.preview = preview
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        row.spacing = 4

        let copy = PreviewButton()
        configure(copy, symbol: .docOnDoc, label: "preview_copy", action: #selector(copyImage(_:)))
        copy.title = NSLocalizedString("personal.capture.copy", comment: "")
        copy.imagePosition = .imageLeading
        configure(folder, symbol: .folder, label: "preview_folder", action: #selector(reveal))
        folder.isHidden = !Defaults[.captureArchive]
        let toggle = PreviewButton()
        configure(toggle, symbol: .characterBubble, label: "preview_overlay", action: #selector(toggleTranslation(_:)))
        toggle.setButtonType(.toggle)
        toggle.title = NSLocalizedString("personal.capture.translation", comment: "")
        toggle.imagePosition = .imageLeading
        toggle.state = preview.showTranslation ? .on : .off
        toggle.contentTintColor = preview.showTranslation ? .controlAccentColor : nil
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let close = PreviewButton()
        configure(close, symbol: .xmark, label: "personal.capture.close", action: #selector(dismiss))
        for view in [copy, folder] { row.addArrangedSubview(view) }
        let copyText = PreviewButton()
        configure(copyText, symbol: .textViewfinder, label: "capture.copy.text", action: #selector(copyRecognizedText))
        preview.$recognizedText.sink { [weak copyText] in copyText?.isEnabled = !$0.isEmpty }.store(in: &observations)
        row.addArrangedSubview(copyText)
        if preview.openQuery != nil {
            let query = PreviewButton()
            configure(query, symbol: .macwindow, label: "capture.open.window", action: #selector(openWindow))
            preview.$recognizedText.sink { [weak query] in query?.isEnabled = !$0.isEmpty }.store(in: &observations)
            row.addArrangedSubview(query)
            let retry = PreviewButton()
            configure(retry, symbol: .arrowClockwise, label: "capture.retry.accurate", action: #selector(retryRecognition))
            retry.title = String(localized: "capture.retry.short")
            retry.imagePosition = .imageLeading
            row.addArrangedSubview(retry)
            preview.$usedFastOCR.sink { [weak self, weak retry] fast in
                retry?.isHidden = !fast
                self?.updateSize()
            }.store(in: &observations)
        }
        if !Defaults[.captureExtractionModel].isEmpty {
            let extract = PreviewButton()
            configure(extract, symbol: .chevronDown, label: "capture.extract.menu", action: #selector(showExtraction(_:)))
            extract.title = String(localized: "capture.extract.menu")
            extract.imagePosition = .imageTrailing
            extract.toolTip = Defaults[.captureExtractionModel]
            row.addArrangedSubview(extract)
        }
        for view in [divider, toggle] { row.addArrangedSubview(view) }
        let selector = PreviewButton()
        configure(selector, symbol: .chevronDown, label: "capture.choose.service", action: #selector(showServices(_:)))
        selector.imagePosition = .imageTrailing
        row.addArrangedSubview(selector)
        preview.$serviceTitle.sink { [weak self, weak selector] title in
            selector?.title = title
            self?.updateSize()
        }.store(in: &observations)
        row.addArrangedSubview(close)
        preview.$showTranslation.sink { [weak toggle] visible in
            toggle?.state = visible ? .on : .off
            toggle?.contentTintColor = visible ? .controlAccentColor : nil
        }.store(in: &observations)

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 1
        status.lineBreakMode = .byTruncatingTail
        for view in [row, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.heightAnchor.constraint(equalToConstant: 28),
            status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            status.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 1),
        ])
        preview.$archive.sink { [weak self] in self?.folder.isEnabled = $0 != nil }.store(in: &observations)
        preview.$status.combineLatest(preview.$archiveFailed, preview.$extractionStatus).sink { [weak self] text, failed, extraction in
            let message = !extraction.isEmpty ? extraction : (failed ? NSLocalizedString("preview_archive_error", comment: "") : text)
            self?.status.stringValue = message
            self?.status.toolTip = message
            self?.status.isHidden = message.isEmpty
            self?.updateSize()
        }.store(in: &observations)
    }

    func updateSize() {
        let statusWidth = status.isHidden ? 0 : min(360, status.intrinsicContentSize.width + 24)
        resizePanel?(CGSize(width: ceil(max(row.fittingSize.width + 16, statusWidth)),
                            height: status.isHidden ? 36 : 54))
    }

    private func configure(_ button: NSButton, symbol: SFSymbol, label: String, action: Selector) {
        let name = NSLocalizedString(label, comment: "")
        button.title = ""
        button.bezelStyle = .accessoryBarAction
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.image = NSImage(systemSymbol: symbol)
        button.imagePosition = .imageOnly
        button.toolTip = name
        button.setAccessibilityLabel(name)
        button.target = self
        button.action = action
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 26).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    @objc private func copyImage(_ sender: NSButton) {
        cancelExtraction()
        let key = preview.image.writeToPasteboard() ? "preview_copied" : "preview_copy_error"
        sender.title = NSLocalizedString(key, comment: "")
        updateSize()
    }

    @objc private func showServices(_ sender: NSButton) {
        let menu = NSMenu()
        if !preview.serviceIDs.isEmpty {
            preview.serviceIDs = ScreenshotPreview.translationServices(Defaults[.shortcutSelectTranslateWindowType])
                .map(\.serviceTypeWithUniqueID)
        }
        for id in preview.serviceIDs {
            let title = QueryServiceFactory.shared.metadata(withTypeId: id)?.title ?? id
            let item = menu.addItem(withTitle: title, action: #selector(selectTranslation(_:)), keyEquivalent: "")
            item.representedObject = id
            item.state = id == preview.selectedID ? .on : .off
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : 0), in: sender)
    }

    @objc private func selectTranslation(_ item: NSMenuItem) {
        if let id = item.representedObject as? String {
            preview.showTranslation = true
            preview.selectService(id)
        }
    }

    @objc private func retryRecognition() {
        cancelExtraction()
        preview.recognize()
    }

    @objc private func openWindow() {
        guard !preview.recognizedText.isEmpty else { return }
        preview.openQuery?(preview.recognizedText)
    }

    @objc private func copyRecognizedText() {
        guard !preview.recognizedText.isEmpty else { return }
        cancelExtraction()
        copyText(preview.recognizedText)
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text, forType: .string)
        preview.extractionStatus = NSLocalizedString(ok ? "preview_copied" : "preview_copy_error", comment: "")
    }

    @objc private func showExtraction(_ sender: NSButton) {
        let menu = NSMenu()
        if preview.extractionTask == nil {
            menu.addItem(withTitle: String(localized: "capture.extract.body"),
                         action: #selector(extractBody), keyEquivalent: "").target = self
            menu.addItem(withTitle: String(localized: "capture.extract.table"),
                         action: #selector(extractTable), keyEquivalent: "").target = self
            if PaddleOCR.matches(Defaults[.captureExtractionModel]) {
                menu.addItem(withTitle: String(localized: "capture.paddle.formula"),
                             action: #selector(extractFormula), keyEquivalent: "").target = self
                if preview.canRelocate {
                    menu.addItem(.separator())
                    let title = preview.usingPaddle
                        ? String(localized: "capture.paddle.restore") : String(localized: "capture.paddle.relocate")
                    menu.addItem(withTitle: title, action: #selector(toggleRecognition), keyEquivalent: "").target = self
                }
            }
        } else {
            menu.addItem(withTitle: String(localized: "cancel"),
                         action: #selector(cancelExtraction), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY : 0), in: sender)
    }

    @objc private func cancelExtraction() {
        preview.extractionTask?.cancel()
        preview.extractionTask = nil
        preview.extractionStatus = ""
    }

    @objc private func extractBody() { extract(.text) }
    @objc private func extractTable() { extract(.table) }

    @objc private func extractFormula() { extract(.formula) }

    @objc private func toggleRecognition() {
        if preview.usingPaddle {
            preview.relocate(nil)
        } else {
            extract(.spotting)
        }
    }

    private func extract(_ mode: LMStudioService.Extraction) {
        let model = Defaults[.captureExtractionModel]
        guard !model.isEmpty, preview.extractionTask == nil else { return }
        let image = preview.image
        preview.extractionStatus = String(localized: "capture.extract.working")
        preview.extractionTask = Task { [weak self] in
            do {
                let text = try await LMStudioService().extract(image, with: model, as: mode)
                try Task.checkCancellation()
                if mode == .spotting {
                    self?.preview.relocate(try PaddleOCR.observations(text))
                } else {
                    self?.copyText(text)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.preview.extractionStatus = error.localizedDescription
            }
            self?.preview.extractionTask = nil
        }
    }

    @objc private func reveal() {
        if let url = preview.archive { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func toggleTranslation(_ sender: NSButton) {
        preview.setTranslationVisible(sender.state == .on)
        sender.contentTintColor = preview.showTranslation ? .controlAccentColor : nil
    }
    @objc private func dismiss() { ScreenshotPreview.hideForCapture() }
}

private struct ScreenshotPreviewImage: View {
    @ObservedObject var preview: ScreenshotPreview

    var body: some View {
        Image(nsImage: preview.image)
            .resizable()
            .overlay {
                if preview.showTranslation {
                    Canvas { context, size in
                        let original = preview.image.size
                        context.scaleBy(x: size.width / original.width, y: size.height / original.height)
                        context.withCGContext { cg in
                            NSGraphicsContext.saveGraphicsState()
                            defer { NSGraphicsContext.restoreGraphicsState() }
                            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                            for region in preview.regions {
                                for mask in region.masks { mask.draw(in: cg) }
                            }
                            for region in preview.regions {
                                region.draw(in: cg)
                            }
                        }
                    }
                    .accessibilityLabel(preview.regions.map(\.copyText).joined(separator: "\n"))
                }
            }
    }
}
