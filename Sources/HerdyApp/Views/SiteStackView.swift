import HerdyCore
import SwiftUI

struct SiteStackView: View {
    private enum Section { case info, relations }

    private let columns = [GridItem(.adaptive(minimum: 255), spacing: 8, alignment: .top)]

    let path: String
    @State private var scan: SiteStackScan?
    @State private var revision = 0
    @State private var section = Section.info

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Technology Stack")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Technology Stack section", selection: $section) {
                    Text("Info").tag(Section.info)
                    Text("Relations").tag(Section.relations)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Spacer()
                Button {
                    revision += 1
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .disabled(scan == nil)
            }
            .padding(16)
            Divider()

            ScrollView {
                GroupBox {
                    VStack(alignment: .leading, spacing: 18) {
                        if section == .info {
                            technologyInfo
                        } else if let scan {
                            relations(scan.relations)
                        }
                        if scan?.isPartial == true {
                            Label("Partial scan: some files were unreadable or exceeded scan limits.", systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if scan == nil {
                            ProgressView("Scanning project files…")
                                .controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                .padding(20)
            }
            .id(section)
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

    @ViewBuilder
    private var technologyInfo: some View {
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
        }
    }

    @ViewBuilder
    private func relations(_ relations: [SiteStackRelation]) -> some View {
        if relations.isEmpty {
            Text("No supported relationships identified in the project files.")
                .foregroundStyle(.secondary)
        } else {
            LazyVStack(spacing: 12) {
                ForEach(relations) { relation in
                    TechnologyRelationRow(relation: relation)
                }
            }
        }
    }
}

private struct TechnologyRelationRow: View {
    let relation: SiteStackRelation

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                node(relation.source)
                VStack(spacing: 4) {
                    Text(relation.kind.rawValue)
                        .font(.caption.weight(.medium))
                    RelationArrow()
                        .stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(height: 12)
                        .accessibilityHidden(true)
                }
                .frame(minWidth: 120, maxWidth: 220)
                node(relation.target)
            }
            Text(relation.files.joined(separator: ", "))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func node(_ technology: SiteTechnology) -> some View {
        HStack(spacing: 8) {
            TechnologyLogo(technology: technology)
            Text(technology.name)
                .font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }
}

private struct RelationArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let tip = CGPoint(x: rect.maxX - 2, y: rect.midY)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + 2, y: tip.y))
            path.addLine(to: tip)
            path.move(to: CGPoint(x: tip.x - 6, y: tip.y - 4))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - 6, y: tip.y + 4))
        }
    }
}

private struct TechnologyCard: View {
    let technology: SiteTechnology
    @State private var isExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    TechnologyLogo(technology: technology)
                    Text(technology.name)
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(technology.name)
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))

            if isExpanded {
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
                .padding([.horizontal, .bottom], 8)
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.separator)
                .allowsHitTesting(false)
        }
    }
}
