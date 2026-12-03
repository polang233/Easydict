// Screenshot translation preview and original-image archive.

import AppKit
import Combine
import Defaults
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
    @Published var archiveFailed = false
    @Published var status = NSLocalizedString("preview_wait", comment: "")
    @Published fileprivate var regions: [TranslatedRegion] = []
    private var task: Task<Void, Never>?

    private init(image: NSImage) {
        self.image = image
    }

    @objc static func hideForCapture() {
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

    static func receive(_ image: NSImage, lines: [EZRecognizedTextObservation], source: Language, target: Language) {
        guard let preview = current, image === preview.image else { return }
        preview.task?.cancel()
        preview.regions = []
        guard !lines.isEmpty else {
            preview.status = NSLocalizedString("preview_empty", comment: "")
            return
        }
        guard #available(macOS 26, *) else {
            preview.status = NSLocalizedString("preview_system", comment: "")
            return
        }
        preview.status = NSLocalizedString("preview_translating", comment: "")
        preview.task = Task {
            let mapper = AppleLanguageMapper.shared
            guard source != .auto, mapper.supportedLanguages[source] != nil,
                  target != .auto, mapper.supportedLanguages[target] != nil else {
                preview.status = NSLocalizedString("preview_languages", comment: "")
                return
            }
            let from = Locale.Language(identifier: mapper.languageCode(for: source))
            let to = Locale.Language(identifier: mapper.languageCode(for: target))
            if from == to {
                preview.status = ""
                return
            }
            let availability = await LanguageAvailability().status(from: from, to: to)
            guard !Task.isCancelled else { return }
            guard availability == .installed else {
                preview.status = NSLocalizedString("preview_languages", comment: "")
                return
            }
            do {
                let session = TranslationSession(installedSource: from, target: to)
                let blocks = PreviewTextBlock.layout(lines, size: image.size, separator: source.requiresWordSpacing ? " " : "",
                                                     leftToRight: from.characterDirection == .leftToRight)
                guard !blocks.isEmpty else {
                    preview.status = NSLocalizedString("preview_empty", comment: "")
                    return
                }
                let requests = blocks.enumerated().map { index, block in
                    TranslationSession.Request(sourceText: block.text, clientIdentifier: String(index))
                }
                let results = try await session.translations(from: requests)
                try Task.checkCancellation()
                let samples = BackgroundSamples(image: image)
                preview.regions = results.compactMap { response in
                    guard let id = response.clientIdentifier, let i = Int(id), blocks.indices.contains(i),
                          !response.targetText.isEmpty else { return nil }
                    return TranslatedRegion(block: blocks[i], translation: response.targetText, samples: samples)
                }
                preview.status = ""
            } catch {
                if !Task.isCancelled { preview.status = error.localizedDescription }
            }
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
        configure(copy, symbol: "doc.on.doc", label: "preview_copy", action: #selector(copyImage(_:)))
        copy.title = NSLocalizedString("personal.capture.copy", comment: "")
        copy.imagePosition = .imageLeading
        configure(folder, symbol: "folder", label: "preview_folder", action: #selector(reveal))
        folder.isHidden = !Defaults[.captureArchive]
        let toggle = PreviewButton()
        configure(toggle, symbol: "character.bubble", label: "preview_overlay", action: #selector(toggleTranslation(_:)))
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
        configure(close, symbol: "xmark", label: "personal.capture.close", action: #selector(dismiss))
        for view in [copy, folder, divider, toggle, close] { row.addArrangedSubview(view) }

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
        preview.$status.combineLatest(preview.$archiveFailed).sink { [weak self] text, failed in
            let message = failed ? NSLocalizedString("preview_archive_error", comment: "") : text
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

    private func configure(_ button: NSButton, symbol: String, label: String, action: Selector) {
        let name = NSLocalizedString(label, comment: "")
        button.title = ""
        button.bezelStyle = .accessoryBarAction
        button.isBordered = true
        button.showsBorderOnlyWhileMouseInside = true
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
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
            return Self(text: observation.firstText, rect: rect, fragments: [rect], rows: [rect], lineHeight: rect.height)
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

    init(block: PreviewTextBlock, translation: String, samples: BackgroundSamples?) {
        masks = block.fragments.map { rect in
            let color = samples?.color(near: rect) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            return (rect.insetBy(dx: -rect.height * 0.13, dy: -rect.height * 0.2), color)
        }
        let background = masks[0].color
        let brightness = 0.299 * background.redComponent + 0.587 * background.greenComponent
            + 0.114 * background.blueComponent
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
            label = NSAttributedString(string: translation, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize),
                .paragraphStyle: style,
                .foregroundColor: brightness > 0.55 ? NSColor.black : NSColor.white,
            ])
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
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                      bytesPerRow: 1024, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        // Interpolating bright glyphs into these samples leaves visible bands on flat backgrounds.
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        size = image.size
        self.context = context
    }

    func color(near rect: CGRect) -> NSColor {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        let y = min(255, max(0, Int(rect.minY / size.height * 256) - 1))
        let colors = [0.25, 0.5, 0.75].map { fraction in
            let x = min(255, max(0, Int((rect.minX + rect.width * fraction) / size.width * 256)))
            let index = y * context.bytesPerRow + x * 4
            return (0..<3).map { CGFloat(pixels[index + $0]) / 255 }
        }
        func median(_ channel: Int) -> CGFloat { colors.map { $0[channel] }.sorted()[1] }
        return NSColor(srgbRed: median(0), green: median(1), blue: median(2), alpha: 1)
    }
}
