import Defaults
import SwiftUI

extension Defaults.Keys {
    static let capturePreview = Key<Bool>("personal.capture.preview", default: true)
    static let captureShowTranslation = Key<Bool>("personal.capture.translation", default: true)
    static let captureArchive = Key<Bool>("personal.capture.archive", default: true)
    static let captureDirectory = Key<String>(
        "personal.capture.directory",
        default: URL.picturesDirectory.appendingPathComponent("Easydict/Screenshots", isDirectory: true).path
    )
}

struct ScreenshotTab: View {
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
                Label("personal.capture.display", systemImage: "viewfinder")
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
                Label("personal.capture.archive", systemImage: "folder")
            } footer: {
                Text("personal.capture.footer")
            }
        }
        .formStyle(.grouped)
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
