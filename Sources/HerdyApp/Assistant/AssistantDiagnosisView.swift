import A2UICore
import A2UISwiftUI
import BasicCatalogSwiftUI
import HerdyCore
import SwiftUI

@MainActor
struct AssistantDiagnosisView: View {
    let diagnosis: SiteDiagnosis
    let openDetails: @MainActor @Sendable () -> Void
    @State private var processor: MessageProcessor?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let surface = processor?.surfaceGroupModel[Self.surfaceID], surface.rootNode != nil {
                Surface(viewModel: surface, catalog: Self.catalog)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "\(diagnosis.site.name) · \(diagnosis.site.runtime)")
                    Text(verbatim: diagnosis.process.label)
                    Text(verbatim: diagnosis.healthDetail)
                    Button("Open Site Details", action: openDetails)
                }
            }
            if let check = diagnosis.varlock {
                GroupBox("Varlock · " + (check.source == .startup ? "Last startup" : check.source == .validation ? "Last local validation" : "Environment")) {
                    VStack(alignment: .leading, spacing: 6) {
                        switch check.status {
                        case .passed: Label("Validation passed", systemImage: "checkmark.circle").foregroundStyle(.green)
                        case .missingSchema: Text("Add .env.schema at the project root.")
                        case .missingCLI: Text("Install Varlock for this project.")
                        case .unchecked: Text("Click Diagnose to validate the environment locally.")
                        case .unavailable: Text("Validation unavailable. Check Sites → Environment.")
                        case .invalid:
                            Label("Validation failed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            ForEach(check.issues, id: \.name) { issue in
                                Text(verbatim: issue.name + " — " + issue.reason.label).font(.callout.monospaced())
                            }
                            Text("Update the project environment locally, then click Diagnose again.")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            }
        }
        .task {
            if processor == nil {
                processor = try? Self.makeProcessor(for: diagnosis, openDetails: openDetails)
            }
        }
    }

    private static let surfaceID = "site_diagnosis"
    private static let detailButtonID = "site_details"
    private static let detailEvent = "open_site_details"
    private static let catalog = BasicCatalogImplementation.makeCatalog(version: .v10)

    static func makeProcessor(
        for diagnosis: SiteDiagnosis, openDetails: @escaping @MainActor @Sendable () -> Void
    ) throws -> MessageProcessor {
        let processor = MessageProcessor(catalog: catalog)
        let surfaceID = Self.surfaceID
        let detailButtonID = Self.detailButtonID
        let detailEvent = Self.detailEvent
        processor.outboundListener = { message in
            guard case .action(let action) = message, action.surfaceID == surfaceID,
                  action.sourceComponentID == detailButtonID, action.name == detailEvent else { return }
            Task { @MainActor in openDetails() }
        }
        let components: [[String: Any]] = [
            ["id": "root", "component": "Card", "child": "diagnosis"],
            ["id": "diagnosis", "component": "Column",
             "children": ["title", "domain", "process", "health", detailButtonID]],
            ["id": "title", "component": "Text", "text": "\(diagnosis.site.name) · \(diagnosis.site.runtime)"],
            ["id": "domain", "component": "Text", "text": diagnosis.site.domain],
            ["id": "process", "component": "Text", "text": "Process: \(diagnosis.process.label)"],
            ["id": "health", "component": "Text", "text": "Health: \(diagnosis.healthDetail)"],
            ["id": detailButtonID, "component": "Button", "child": "details_label",
             "action": ["event": ["name": detailEvent]]],
            ["id": "details_label", "component": "Text", "text": "Open Site Details"]
        ]
        let messages: [[String: Any]] = [
            ["version": "1.0", "createSurface": ["surfaceId": surfaceID, "catalogId": catalog.id]],
            ["version": "1.0", "updateComponents": ["surfaceId": surfaceID, "components": components]]
        ]
        let parser = MessageParser()
        try processor.process(messages: messages.map {
            try parser.decode(jsonData: JSONSerialization.data(withJSONObject: $0))
        })
        return processor
    }
}
