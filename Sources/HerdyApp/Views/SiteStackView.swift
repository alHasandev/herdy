import HerdyCore
import SwiftUI

struct SiteStackView: View {
    let path: String
    @State private var scan: SiteStackScan?
    @State private var revision = 0

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Technology Stack").font(.headline)
                    Spacer()
                    Button {
                        revision += 1
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(scan == nil)
                }
                Text("Detected from project files, including subprojects. Dependencies and configuration do not confirm active use. Versions shown are declarations.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let scan {
                    if scan.technologies.isEmpty {
                        Text("No supported technologies identified in readable project files.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(SiteTechnology.Category.allCases, id: \.self) { category in
                        let technologies = scan.technologies.filter { $0.category == category }
                        if !technologies.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(category.rawValue).font(.subheadline.weight(.semibold))
                                ForEach(technologies) { technology in
                                    DisclosureGroup {
                                        VStack(alignment: .leading, spacing: 4) {
                                            ForEach(technology.evidence, id: \.self) { evidence in
                                                Text(evidence)
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 4)
                                    } label: {
                                        Text(technology.name)
                                    }
                                }
                            }
                        }
                    }
                    if scan.isPartial {
                        Label("Partial scan: some files were unreadable or exceeded scan limits.", systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView("Scanning project files…")
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
        .task(id: "\(path):\(revision)") {
            scan = nil
            let projectPath = path
            let worker = Task.detached(priority: .utility) {
                SiteStackDetector.scan(path: projectPath)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            scan = result
        }
    }
}
