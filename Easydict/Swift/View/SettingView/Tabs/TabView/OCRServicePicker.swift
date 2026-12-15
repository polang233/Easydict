import Defaults
import SFSafeSymbols
import SwiftUI

/// Both tabs edit the same OCR service. Each LM Studio instance has its own vision model.
struct OCRServicePicker: View {
    @Default(.ocrServiceID) private var serviceID
    @Default(.lmStudioOCRModels) private var selections
    @State private var localServiceID: String?
    @State private var models: [String] = []
    @State private var catalogError: String?
    @State private var refreshID = UUID()

    var body: some View {
        Picker("setting.advance.ocr_service", selection: $serviceID) {
            Text("setting.advance.ocr_service.apple").tag(ServiceType.apple.rawValue)
            ForEach(DetectManager.ocrServiceIDs, id: \.self) { identifier in
                if let metadata = QueryServiceFactory.shared.metadata(withTypeId: identifier) {
                    Text(verbatim: metadata.title).tag(identifier)
                }
            }
        }
        .onAppear {
            if serviceID != ServiceType.apple.rawValue, !DetectManager.ocrServiceIDs.contains(serviceID) {
                serviceID = ServiceType.apple.rawValue
            }
        }
        .task(id: serviceID) { await loadModels() }
        .id(refreshID)
        .onReceive(NotificationCenter.default.publisher(for: .serviceHasUpdated)) { _ in refreshID = UUID() }
        if isLocalStudio {
            HStack {
                Picker("capture.ocr.model", selection: modelSelection) {
                    Text("capture.ocr.choose").tag("")
                    ForEach(models, id: \.self) { model in
                        Text(verbatim: model).tag(model)
                    }
                    if !selected.isEmpty, !models.contains(selected) {
                        Text(verbatim: selected).tag(selected)
                    }
                }
                Button {
                    refreshID = UUID()
                } label: {
                    Image(systemSymbol: .arrowClockwise)
                }
                .help("capture.ocr.refresh")
                .accessibilityLabel(Text("capture.ocr.refresh"))
            }
        }
        VStack(alignment: .leading, spacing: 3) {
            if serviceID == ServiceType.apple.rawValue {
                Text("capture.ocr.detail")
            } else if isLocalStudio {
                if selected.isEmpty {
                    Text("capture.ocr.studio")
                } else if PaddleOCR.matches(selected) {
                    Text("capture.ocr.paddle")
                } else {
                    Text("capture.ocr.text_only")
                }
                if let catalogError {
                    Text(verbatim: catalogError)
                } else if !models.isEmpty, !selected.isEmpty, !models.contains(selected) {
                    Text("capture.ocr.missing")
                }
            } else {
                Text("setting.advance.ocr_service.description")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    private var isLocalStudio: Bool { serviceID == localServiceID }

    private var selected: String { selections[serviceID] ?? "" }

    private var modelSelection: Binding<String> {
        Binding(get: { selected }, set: { selections[serviceID] = $0 })
    }

    @MainActor
    private func loadModels() async {
        let identifier = serviceID
        models = []
        catalogError = nil
        guard ServiceIdentifier(identifier).serviceType == .lmStudio,
              let service = QueryServiceFactory.shared.service(withTypeId: identifier) as? LMStudioService,
              service.hasLocalEndpoint else {
            localServiceID = nil
            return
        }
        localServiceID = identifier
        do {
            let available = try await service.localVisionModels()
            guard !Task.isCancelled, identifier == serviceID else { return }
            models = available
            if available.isEmpty {
                catalogError = String(localized: "capture.extract.empty")
            } else if selections[identifier] == nil, available.contains(Defaults[service.modelKey]) {
                // Preserve existing dedicated vision services without inheriting text-only translators.
                selections[identifier] = Defaults[service.modelKey]
            }
        } catch {
            guard !Task.isCancelled, identifier == serviceID else { return }
            catalogError = String(localized: "capture.ocr.offline")
        }
    }
}
