import Defaults
import SFSafeSymbols
import SwiftUI

extension Defaults.Keys {
    static let captureTranslationService = Key<String>("personal.capture.translationService", default: "")
    static let capturePreview = Key<Bool>("personal.capture.preview", default: true)
    static let captureShowTranslation = Key<Bool>("personal.capture.translation", default: true)
    static let captureArchive = Key<Bool>("personal.capture.archive", default: true)
    static let captureDirectory = Key<String>(
        "personal.capture.directory",
        default: URL.picturesDirectory.appendingPathComponent("Easydict/Screenshots", isDirectory: true).path
    )
}

struct ScreenshotTab: View {
    @Default(.captureTranslationService) private var translationService
    @Default(.ocrServiceID) private var ocrServiceID
    @Default(.shortcutSelectTranslateWindowType) private var windowType
    @State private var services: [QueryService] = []
    @Default(.capturePreview) private var preview
    @Default(.captureShowTranslation) private var translated
    @Default(.captureArchive) private var archive
    @Default(.captureDirectory) private var directory

    var body: some View {
        Form {
            Section {
                Toggle("personal.capture.preview", isOn: $preview)
                Toggle("personal.capture.translated", isOn: $translated)
                    .disabled(!preview)
            } header: {
                Label("personal.capture.display", systemSymbol: .viewfinder)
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
                // Same setting as the OCR service in the Advanced tab.
                Picker("setting.advance.ocr_service", selection: $ocrServiceID) {
                    Text("setting.advance.ocr_service.apple").tag(ServiceType.apple.rawValue)
                    ForEach(DetectManager.ocrServiceIDs, id: \.self) { identifier in
                        if let metadata = QueryServiceFactory.shared.metadata(withTypeId: identifier) {
                            Text(verbatim: metadata.title).tag(identifier)
                        }
                    }
                }
            } footer: {
                Text("capture.ocr.detail")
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
        .onAppear {
            if !DetectManager.ocrServiceIDs.contains(ocrServiceID) {
                ocrServiceID = ServiceType.apple.rawValue
            }
            refreshServices()
        }
        .onChange(of: windowType) { _ in refreshServices() }
        .onReceive(NotificationCenter.default.publisher(for: .serviceHasUpdated)) { _ in refreshServices() }
    }

    private func refreshServices() {
        services = ScreenshotPreview.translationServices(windowType)
        if !services.contains(where: { $0.serviceTypeWithUniqueID == translationService }), !translationService.isEmpty {
            translationService = ""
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
