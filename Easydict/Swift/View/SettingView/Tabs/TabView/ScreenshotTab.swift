import Defaults
import SFSafeSymbols
import SwiftUI

extension Defaults.Keys {
    static let captureTranslationService = Key<String>("personal.capture.translationService", default: "")
    static let captureExtractionEngine = Key<String>("personal.capture.extractionEngine", default:
        UserDefaults.standard.bool(forKey: "personal.capture.xiaomiOCR") ? InstalledVisionModel.previousXiaomiID : "default")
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
    @Default(.captureExtractionEngine) private var extractionEngine
    @Default(.shortcutSelectTranslateWindowType) private var windowType
    @State private var visionModels: [InstalledVisionModel] = []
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
                Picker("capture.extract.engine", selection: $extractionEngine) {
                    Text("capture.default.ocr").tag("default")
                    ForEach(visionModels) { model in Text(verbatim: model.name).tag(model.id) }
                    if extractionEngine != "default", !visionModels.contains(where: { $0.id == extractionEngine }) {
                        Text("capture.missing.ocr").tag(extractionEngine)
                    }
                }
                .disabled(!preview)
            } footer: {
                Text("capture.extract.detail")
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
        .onAppear { visionModels = InstalledVisionModel.available(); refreshServices() }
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
