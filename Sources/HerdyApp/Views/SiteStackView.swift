import HerdyCore
import SwiftUI

struct SiteStackView: View {
    private let columns = [GridItem(.adaptive(minimum: 255), spacing: 8, alignment: .top)]

    let path: String
    @State private var scan: SiteStackScan?
    @State private var revision = 0

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Technology Stack")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        revision += 1
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(scan == nil)
                }
                Text("Detected from project files and subprojects. Expand a technology to see the source files and any declared versions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let scan {
                    if scan.technologies.isEmpty {
                        Text("No supported technologies identified in readable project files.")
                            .foregroundStyle(.secondary)
                    }
                    let categories = Dictionary(grouping: scan.technologies, by: \.category)
                    ForEach(SiteTechnology.Category.allCases, id: \.self) { category in
                        let technologies = categories[category, default: []]
                        if !technologies.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(category.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityAddTraits(.isHeader)
                                LazyVGrid(columns: columns, spacing: 8) {
                                    ForEach(technologies) { technology in
                                        TechnologyCard(technology: technology)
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

private struct TechnologyCard: View {
    let technology: SiteTechnology

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                Divider()
                ForEach(technology.evidence, id: \.self) { evidence in
                    Text(evidence)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            HStack(spacing: 10) {
                TechnologyLogo(technology: technology)
                Text(technology.name)
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .padding(8)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.separator)
                .allowsHitTesting(false)
        }
    }
}
