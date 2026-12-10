// Screenshot translation preview and original-image archive.

import AppKit
import Combine
import Defaults
import SFSafeSymbols
import SwiftUI
import Translation

@MainActor
final class ScreenshotPreview: NSObject, ObservableObject {
    private static var imagePanel: NSPanel?
    private static var controlPanel: NSPanel?
    private static var current: ScreenshotPreview?

    let image: NSImage
    @Published var showTranslation = Defaults[.captureShowTranslation]
    @Published var archive: URL?
    @Published var extractionStatus = ""
    @Published var archiveFailed = false
    @Published var status = NSLocalizedString("preview_wait", comment: "")
    @Published fileprivate var regions: [TranslatedRegion] = []
    @Published fileprivate var serviceTitle = NSLocalizedString("capture.translate", comment: "")
    @Published fileprivate var recognizedText = ""
    fileprivate var serviceIDs: [String] = []
    fileprivate var selectedID: String?
    private var cached: [String: [TranslatedRegion]] = [:]
    private var translateWith: ((String) async throws -> [TranslatedRegion])?
    private var task: Task<Void, Never>?

    private init(image: NSImage) {
        self.image = image
    }

    @objc static func hideForCapture() {
        (controlPanel?.contentView as? ScreenshotControls)?.extractionButton?.cancel()
        controlPanel?.orderOut(nil)
        imagePanel?.orderOut(nil)
        current?.task?.cancel()
        current = nil
    }

    @objc static func present(_ image: NSImage, frame: CGRect, visibleFrame: CGRect) {
        hideForCapture()
        let preview = ScreenshotPreview(image: image)
        let showsPreview = Defaults[.capturePreview]
        if Defaults[.captureArchive] {
            preview.archiveOriginal(in: URL(fileURLWithPath: Defaults[.captureDirectory], isDirectory: true),
                                    showsPreview: showsPreview)
        }
        guard showsPreview else { return }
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
        guard let data = image.pngData() else {
            reportFailure()
            return
        }
        Task {
            do {
                archive = try await Task.detached {
                    let fm = FileManager.default
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    let time = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                    let file = directory.appendingPathComponent("\(time)-\(UUID().uuidString).png")
                    try data.write(to: file, options: .atomic)
                    return file
                }.value
            } catch {
                reportFailure()
            }
        }
    }

    static func translationServices(_ window: EZWindowType) -> [QueryService] {
        LocalStorage.shared().enabledServices(window).filter {
            $0.supportedQueryType().contains(.translation) && ![.polishing, .summary].contains($0.serviceType())
        }
    }

    fileprivate func selectService(_ id: String) {
        guard serviceIDs.contains(id), let translateWith else { return }
        task?.cancel()
        extractionStatus = ""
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
                cached[id] = translated
                regions = translated
                status = ""
            } catch {
                guard !Task.isCancelled else { return }
                regions = []
                status = error.localizedDescription
            }
        }
    }

    static func receive(_ image: NSImage, lines: [EZRecognizedTextObservation], text: String, source: Language, target: Language) {
        guard let preview = current, image === preview.image else { return }
        preview.task?.cancel()
        preview.recognizedText = text
        preview.cached = [:]
        preview.regions = []
        preview.translateWith = nil
        preview.serviceIDs = []
        preview.selectedID = nil
        preview.serviceTitle = NSLocalizedString("capture.translate", comment: "")
        guard !lines.isEmpty else {
            preview.status = NSLocalizedString(text.isEmpty ? "preview_empty" : "capture.no.positions", comment: "")
            return
        }
        guard source != .auto, target != .auto else {
            preview.status = NSLocalizedString("capture.unknown.languages", comment: "")
            return
        }
        let window = Defaults[.shortcutSelectTranslateWindowType]
        let services = translationServices(window)
        let ids = services.map(\.serviceTypeWithUniqueID)
        guard !ids.isEmpty else {
            preview.status = NSLocalizedString("capture.no.services", comment: "")
            return
        }
        let blocks = PreviewTextBlock.layout(lines, size: image.size, separator: source.requiresWordSpacing ? " " : "",
                                             leftToRight: source.localeLanguage.characterDirection == .leftToRight)
        guard !blocks.isEmpty else {
            preview.status = NSLocalizedString("preview_empty", comment: "")
            return
        }
        let samples = BackgroundSamples(image: image)
        let runs = blocks.map { $0.colorRuns(samples: samples, separator: source.requiresWordSpacing ? " " : "") }
        let bases = runs.map { $0.max(by: { $0.text.count < $1.text.count })?.color ?? NSColor.black }
        preview.serviceIDs = ids
        preview.translateWith = { id in
            guard let service = QueryServiceFactory.shared.service(withTypeId: id) else {
                throw QueryError(type: .parameter, message: NSLocalizedString("capture.no.services", comment: ""))
            }
            service.windowType = window
            service.queryType = .translation
            service.queryModel.actionType = .ocrQuery
            service.queryModel.userSourceLanguage = source
            service.queryModel.userTargetLanguage = target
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
            for index in blocks.indices {
                let answer = try await translate(blocks[index].text)
                let styled = NSMutableAttributedString(string: answer, attributes: [.foregroundColor: bases[index]])
                for run in runs[index] where run.color != bases[index] {
                    if let phrase = try? await translate(run.text) {
                        TranslatedRegion.tintMatches(of: phrase, in: styled, color: run.color)
                    }
                }
                try Task.checkCancellation()
                output.append(TranslatedRegion(block: blocks[index], translation: styled, samples: samples))
            }
            return output
        }
        let configured = Defaults[.captureTranslationService]
        let first = services.first { service in
            service.queryModel.inputText = text
            service.queryModel.userSourceLanguage = source
            return service.enabledQuery && service.enabledAutoQuery
        }
        let chosen = ids.contains(configured) ? configured : first?.serviceTypeWithUniqueID
        if Defaults[.autoQueryOCRText], let chosen {
            preview.selectService(chosen)
        } else {
            preview.status = NSLocalizedString("capture.choose.service", comment: "")
        }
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
    private(set) var extractionButton: XiaomiScreenshotOCRButton?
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
        if Defaults[.captureExtractionEngine] != "default" {
            let button = XiaomiScreenshotOCRButton(image: preview.image) { [weak preview] message in
                preview?.extractionStatus = message
            }
            extractionButton = button
            row.addArrangedSubview(button)
        } else {
            let button = PreviewButton()
            configure(button, symbol: .textViewfinder, label: "capture.copy.text", action: #selector(copyRecognizedText))
            preview.$recognizedText.sink { [weak button] in button?.isEnabled = !$0.isEmpty }.store(in: &observations)
            row.addArrangedSubview(button)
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
        let key = preview.image.writeToPasteboard() ? "preview_copied" : "preview_copy_error"
        sender.title = NSLocalizedString(key, comment: "")
        updateSize()
    }

    @objc private func showServices(_ sender: NSButton) {
        let menu = NSMenu()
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

    @objc private func copyRecognizedText() {
        guard !preview.recognizedText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(preview.recognizedText, forType: .string)
        preview.extractionStatus = NSLocalizedString(ok ? "preview_copied" : "preview_copy_error", comment: "")
    }

    @objc private func reveal() {
        if let url = preview.archive { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @objc private func toggleTranslation(_ sender: NSButton) {
        preview.showTranslation = sender.state == .on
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
                        for region in preview.regions {
                            for mask in region.masks {
                                context.fill(Path(mask.rect), with: .color(Color(nsColor: mask.color)))
                            }
                        }
                        context.withCGContext { cg in
                            NSGraphicsContext.saveGraphicsState()
                            defer { NSGraphicsContext.restoreGraphicsState() }
                            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                            for region in preview.regions {
                                region.text.draw(with: region.frame, options: .usesLineFragmentOrigin)
                            }
                        }
                    }
                    .accessibilityLabel(preview.regions.map { $0.text.string }.joined(separator: "\n"))
                }
            }
    }
}

/// All geometry is in image points, measured from the top left.
private struct PreviewTextBlock {
    var text: String
    var rect: CGRect
    var sources: [EZRecognizedTextObservation]
    var fragments: [CGRect]
    var rows: [CGRect]
    var lineHeight: CGFloat
    var isAloneOnRow = true
    var centered = false

    static func layout(_ observations: [EZRecognizedTextObservation], size: CGSize, separator: String,
                       leftToRight: Bool) -> [Self] {
        let fragments = observations.compactMap { observation -> Self? in
            let box = observation.boundingBox
            let rect = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                              width: box.width * size.width, height: box.height * size.height)
            guard !rect.isEmpty, !observation.firstText.isEmpty else { return nil }
            return Self(text: observation.firstText, rect: rect, sources: [observation], fragments: [rect], rows: [rect], lineHeight: rect.height)
        }.sorted { $0.rect.midY < $1.rect.midY }
        guard !fragments.isEmpty else { return [] }
        let heights = fragments.map(\.lineHeight).sorted()
        let typicalHeight = heights[heights.count / 2]
        var bands: [[Self]] = []
        for fragment in fragments {
            if let anchor = bands.last?.first,
               fragment.rect.midY - anchor.rect.midY < min(fragment.lineHeight, anchor.lineHeight) * 0.45 {
                bands[bands.count - 1].append(fragment)
            } else {
                bands.append([fragment])
            }
        }

        var blocks: [Self] = []
        var previousBandWasSingle = false
        for band in bands {
            var row: [Self] = []
            for fragment in band.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if leftToRight, let last = row.last {
                    let gap = fragment.rect.minX - last.rect.maxX
                    let height = min(fragment.lineHeight, last.lineHeight)
                    if abs(gap) <= height * 0.65 {
                        let index = row.count - 1
                        row[index].text += separator + fragment.text
                        row[index].rect = last.rect.union(fragment.rect)
                        row[index].rows = [row[index].rect]
                        row[index].sources += fragment.sources
                        row[index].fragments.append(fragment.rect)
                        continue
                    }
                }
                row.append(fragment)
            }
            if leftToRight, previousBandWasSingle, row.count == 1, let next = row.first,
               let last = blocks.last, last.continues(with: next.rect) {
                let index = blocks.count - 1
                blocks[index].text += separator + next.text
                blocks[index].rect = last.rect.union(next.rect)
                blocks[index].rows.append(next.rect)
                blocks[index].sources += next.sources
                blocks[index].fragments += next.fragments
            } else {
                for index in row.indices { row[index].isAloneOnRow = row.count == 1 }
                blocks += row
            }
            previousBandWasSingle = row.count == 1
        }

        // Infer the local column from nearby wrapped prose, even in an off-center crop.
        let paragraphs = blocks.filter { $0.rows.count > 1 }
        for index in blocks.indices {
            let block = blocks[index]
            let rowHeights = block.rows.map(\.height).sorted()
            let height = rowHeights[rowHeights.count / 2]
            blocks[index].lineHeight = (0.75 ... 1.28).contains(height / typicalHeight) ? typicalHeight : height
            guard block.isAloneOnRow, block.rows.count == 1 else { continue }
            blocks[index].centered = paragraphs.contains { paragraph in
                let column = paragraph.rect
                let verticalGap = max(column.minY - block.rect.maxY, block.rect.minY - column.maxY)
                return verticalGap >= 0 && verticalGap < height * 10
                    && block.rect.minX - column.minX > height * 2 && column.maxX - block.rect.maxX > height * 2
                    && abs(column.midX - block.rect.midX) < column.width * 0.16
            }
        }
        return blocks
    }

    /// Keep adjacent words of a similar color in one translation request.
    func colorRuns(samples: BackgroundSamples?, separator: String) -> [(text: String, color: NSColor)] {
        var runs: [(text: String, color: NSColor)] = []
        func append(_ text: String, _ color: NSColor) {
            if let previous = runs.last?.color,
               max(abs(previous.redComponent - color.redComponent), abs(previous.greenComponent - color.greenComponent),
                   abs(previous.blueComponent - color.blueComponent)) < 0.16 {
                runs[runs.count - 1].text += text
            } else {
                runs.append((text, color))
            }
        }
        for (index, source) in sources.enumerated() {
            if index > 0, !runs.isEmpty { runs[runs.count - 1].text += separator }
            let string = source.firstText as NSString
            let background = samples?.color(near: fragments[index]) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let light = background.brightnessComponent > 0.55 ? CGFloat(0) : 1
            let fallback = samples?.ink(in: source.boundingBox, background: background)
                ?? NSColor(srgbRed: light, green: light, blue: light, alpha: 1)
            var end = 0
            for word in source.words ?? [] {
                let start = word.range.location
                guard start >= end, NSMaxRange(word.range) <= string.length else { continue }
                let color = samples?.ink(in: word.box, background: background) ?? fallback
                let range = NSRange(location: end, length: NSMaxRange(word.range) - end)
                let piece = string.substring(with: range)
                append(piece, piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (runs.last?.color ?? color) : color)
                end = NSMaxRange(word.range)
            }
            if end < string.length {
                append(string.substring(from: end), end == 0 ? fallback : (runs.last?.color ?? fallback))
            }
        }
        return runs
    }

    private func continues(with next: CGRect) -> Bool {
        guard let previous = rows.last else { return false }
        let height = min(previous.height, next.height)
        let gap = next.minY - previous.maxY
        // Allow a first-line indent. Later lines must return to the paragraph margin.
        let leftOffset = next.minX - previous.minX
        return gap >= -height * 0.3 && gap <= height * 0.8
            && max(previous.height, next.height) <= height * 1.55 && previous.width >= height * 10
            && leftOffset >= -height * (rows.count == 1 ? 1.65 : 0.4) && leftOffset <= height * 0.4
    }
}

private struct TranslatedRegion {
    let masks: [(rect: CGRect, color: NSColor)]
    let frame: CGRect
    let text: NSAttributedString

    /// Color confident phrase matches in the complete translation, preserving its grammar and word order.
    static func tintMatches(of phrase: String, in target: NSMutableAttributedString, color: NSColor) {
        var words: [String] = []
        phrase.enumerateSubstrings(in: phrase.startIndex..<phrase.endIndex, options: .byWords) { word, _, _, _ in
            if let word, word.rangeOfCharacter(from: .alphanumerics) != nil { words.append(word) }
        }
        var start = 0
        let text = target.string as NSString
        while start < words.count {
            var end = min(start + 12, words.count)
            while end > start {
                let candidate = words[start..<end]
                let length = candidate.reduce(0) { $0 + $1.count }
                if length < 2 || (candidate.count == 1 && length < 5 && words.count > 1) { end = start; break }
                let pattern = candidate.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"[\s\p{P}]*"#)
                let left = candidate.first?.first?.isASCII == true ? #"(?<![a-zA-Z0-9])"# : ""
                let right = candidate.last?.last?.isASCII == true ? #"(?![a-zA-Z0-9])"# : ""
                let match = text.range(of: left + pattern + right, options: [.regularExpression, .caseInsensitive])
                if match.location != NSNotFound {
                    target.addAttribute(.foregroundColor, value: color, range: match)
                    break
                }
                end -= 1
            }
            start = max(start + 1, end)
        }
    }

    init(block: PreviewTextBlock, translation: NSAttributedString, samples: BackgroundSamples?) {
        masks = block.fragments.map { rect in
            let color = samples?.color(near: rect) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            return (rect.insetBy(dx: -rect.height * 0.13, dy: -rect.height * 0.2), color)
        }
        let style = NSMutableParagraphStyle()
        style.alignment = block.centered ? .center : .natural
        if let first = block.rows.first, block.rows.count > 1 {
            let indent = first.minX - block.rect.minX
            if indent > block.lineHeight * 0.3 { style.firstLineHeadIndent = indent }
        }
        let height = block.lineHeight
        var box = block.rect.insetBy(dx: 0, dy: -height * 0.12)
        let single = block.rows.count == 1
        style.lineBreakMode = single ? .byClipping : .byWordWrapping
        var fontSize = height * 0.84
        var label: NSAttributedString
        var measured: CGRect
        repeat {
            let styled = NSMutableAttributedString(attributedString: translation)
            styled.addAttributes([.font: NSFont.systemFont(ofSize: fontSize), .paragraphStyle: style],
                                 range: NSRange(location: 0, length: styled.length))
            label = styled
            let constraint = CGSize(width: single ? .greatestFiniteMagnitude : box.width, height: .greatestFiniteMagnitude)
            measured = label.boundingRect(with: constraint, options: .usesLineFragmentOrigin)
            if measured.height <= box.height && measured.width <= box.width { break }
            fontSize *= 0.92
        } while fontSize >= height * 0.14
        if single {
            box.origin.y = box.midY - measured.height / 2
            box.size.height = measured.height
        }
        frame = box
        text = label
    }
}

/// Sample a strip just outside each text line from a small sRGB copy of the screenshot.
private struct BackgroundSamples {
    let context: CGContext
    let size: CGSize

    init?(image: NSImage) {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, 3072 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        // Interpolating bright glyphs into these samples leaves visible bands on flat backgrounds.
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        size = image.size
        self.context = context
    }

    /// Sample the strongest stroke pixels. Background and antialiased edges occupy most of a word box.
    func ink(in box: CGRect, background: NSColor) -> NSColor? {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CGFloat(context.width), height = CGFloat(context.height)
        let left = max(0, Int(box.minX * width)), right = min(context.width, Int(ceil(box.maxX * width)))
        let top = max(0, Int((1 - box.maxY) * height)), bottom = min(context.height, Int(ceil((1 - box.minY) * height)))
        guard right > left, bottom > top else { return nil }
        let bg = [background.redComponent, background.greenComponent, background.blueComponent].map { Int($0 * 255) }
        var histogram: [Int: Int] = [:]
        var strongest = 0
        let step = max(1, Int(sqrt(Double((right - left) * (bottom - top)) / 1600)))
        for y in stride(from: top, to: bottom, by: step) {
            for x in stride(from: left, to: right, by: step) {
                let i = y * context.bytesPerRow + x * 4
                let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                let distance = abs(r - bg[0]) + abs(g - bg[1]) + abs(b - bg[2])
                guard distance > 36 else { continue }
                strongest = max(strongest, distance)
                histogram[r << 16 | g << 8 | b, default: 0] += 1
            }
        }
        let candidates = histogram.filter { entry in
            let k = entry.key
            return abs((k >> 16) - bg[0]) + abs(((k >> 8) & 255) - bg[1]) + abs((k & 255) - bg[2]) >= strongest * 3 / 4
        }
        guard let key = candidates.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { return nil }
        return NSColor(srgbRed: CGFloat(key >> 16) / 255, green: CGFloat((key >> 8) & 255) / 255,
                       blue: CGFloat(key & 255) / 255, alpha: 1)
    }

    func color(near rect: CGRect) -> NSColor {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        let y = min(context.height - 1, max(0, Int(rect.minY / size.height * CGFloat(context.height)) - 1))
        let colors = [0.25, 0.5, 0.75].map { fraction in
            let x = min(context.width - 1, max(0, Int((rect.minX + rect.width * fraction) / size.width * CGFloat(context.width))))
            let index = y * context.bytesPerRow + x * 4
            return (0..<3).map { CGFloat(pixels[index + $0]) / 255 }
        }
        func median(_ channel: Int) -> CGFloat { colors.map { $0[channel] }.sorted()[1] }
        return NSColor(srgbRed: median(0), green: median(1), blue: median(2), alpha: 1)
    }
}
