import HerdyCore
import SwiftUI

struct FeatureGraphCanvas: View {
    let diagram: FeatureGraphDiagram
    let language: FeatureGraphLanguage
    @Binding var selection: String?
    let canDrillDown: Bool
    let drillDown: @MainActor (String) -> Void

    @State private var scale: CGFloat?
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { geometry in
            let layout = FeatureFlowLayout(diagram)
            let fit = fittedScale(layout.size, in: geometry.size)
            let zoom = max(min(fit, 0.35), min(2, (scale ?? fit) * magnification))
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                content(layout)
                    .scaleEffect(zoom, anchor: .topLeading)
                    .offset(x: offset.width + drag.width, y: offset.height + drag.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 6)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                })
            .simultaneousGesture(MagnifyGesture()
                .updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { value in
                    scale = max(min(fit, 0.35), min(2, (scale ?? fit) * value.magnification))
                })
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 10) {
                    zoomButton("Zoom Out", image: "minus.magnifyingglass") { scale = max(min(fit, 0.35), zoom / 1.25) }
                    zoomButton("Zoom In", image: "plus.magnifyingglass") { scale = min(2, zoom * 1.25) }
                    zoomButton("Fit Diagram", image: "arrow.up.left.and.arrow.down.right") {
                        scale = nil
                        offset = .zero
                    }
                }
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(10)
            }
        }
    }

    @MainActor
    static func export(
        _ diagram: FeatureGraphDiagram, language: FeatureGraphLanguage = .english,
        format: DiagramExportFormat, colorScheme: ColorScheme, stale: Bool
    ) throws -> Data {
        let warning = language == .indonesian
            ? "Kode sumber berubah. Periksa kembali rujukannya."
            : "Source changed. Verify references."
        let title = diagram.title.text(language)
        let limitation = diagram.limitation.text(language)
        if format == .markdown {
            let note = stale ? "> \(warning)\n\n" : ""
            let detail = limitation.isEmpty ? "" : "\(markdownText(limitation))\n\n"
            return Data(("# \(markdownText(title))\n\n" + note + detail + diagram.mermaidMarkdown(language: language)).utf8)
        }

        let layout = FeatureFlowLayout(diagram)
        let view = FeatureGraphCanvas(diagram: diagram, language: language, selection: .constant(nil), canDrillDown: false) { _ in }
        let export = VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.title2.bold())
            if stale {
                Label(warning, systemImage: "exclamationmark.triangle")
            }
            if !limitation.isEmpty {
                Text(verbatim: limitation).font(.callout)
            }
            view.content(layout, interactive: false)
        }
        .padding(20)
        .frame(width: layout.size.width + 40)
        .background(Color(nsColor: .underPageBackgroundColor))
        .environment(\.colorScheme, colorScheme)
        var size = CGSize(width: layout.size.width + 40, height: layout.size.height + 160)
        ImageRenderer(content: export).render { measured, _ in size = measured }
        return try DiagramExport.render(export, as: format, size: size)
    }

    private static func markdownText(_ value: String) -> String {
        value.split(whereSeparator: \.isNewline).joined(separator: " ").map { character in
            "\\\u{60}*_{}[]()#+-.!<>|&~".contains(character) ? "\\\(character)" : String(character)
        }.joined()
    }

    private func fittedScale(_ content: CGSize, in viewport: CGSize) -> CGFloat {
        max(0.1, min(1, viewport.width / content.width, viewport.height / content.height))
    }

    private func zoomButton(_ title: String, image: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: image).labelStyle(.iconOnly) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
    }

    private func content(_ layout: FeatureFlowLayout, interactive: Bool = true) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.links) { link in
                let color: Color = link.edge.inferred ? .orange : .secondary
                link.path.stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: link.edge.inferred ? [5, 3] : []))
                link.arrow.fill(color)
                let label = link.edge.displayLabel(in: language)
                if !label.isEmpty {
                    Text(verbatim: label)
                        .font(.system(size: 11, weight: .medium))
                        .padding(3)
                        .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                        .frame(maxWidth: 110)
                        .fixedSize(horizontal: false, vertical: true)
                        .position(link.label)
                }
            }
            ForEach(diagram.nodes) { node in
                if let frame = layout.frames[node.id] {
                    nodeCard(node, interactive: interactive)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }

    private func nodeCard(_ node: FeatureGraphDiagram.Node, interactive: Bool) -> some View {
        let title = node.title.text(language)
        let action = language == .indonesian ? "Jelajahi" : "Explore"
        return HStack(spacing: 4) {
            if interactive {
                Button { selection = node.id } label: { nodeTitle(node) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == node.id ? .isSelected : [])
            } else {
                nodeTitle(node)
            }
            if interactive, canDrillDown {
                Button { drillDown(node.id) } label: {
                    Image(systemName: "chevron.right").frame(width: 22, height: 36)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(action) \(title)")
                .help("\(action) \(title)")
            }
        }
        .padding(.horizontal, 10)
        .frame(width: FeatureFlowLayout.nodeSize.width, height: FeatureFlowLayout.nodeSize.height)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selection == node.id ? Color.accentColor : .secondary.opacity(0.45), lineWidth: selection == node.id ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    private func nodeTitle(_ node: FeatureGraphDiagram.Node) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: node.title.text(language)).font(.callout.weight(.semibold)).lineLimit(4)
            if node.inferred {
                Label(language.inference, systemImage: "sparkle.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .help(node.title.text(language))
    }
}

private struct FeatureFlowLayout {
    struct Link: Identifiable {
        let id: Int
        let edge: FeatureGraphDiagram.Edge
        let path: Path
        let arrow: Path
        let label: CGPoint
    }

    static let nodeSize = CGSize(width: 186, height: 92)
    let size: CGSize
    let frames: [String: CGRect]
    let links: [Link]

    init(_ diagram: FeatureGraphDiagram) {
        let outgoing = Dictionary(grouping: diagram.edges, by: \.from)
        let incoming = Set(diagram.edges.filter { $0.from != $0.to }.map(\.to))
        let roots = diagram.nodes.filter { !incoming.contains($0.id) }.map(\.id)
        var rank: [String: Int] = [:]
        var queue = roots
        roots.forEach { rank[$0] = 0 }
        for node in diagram.nodes {
            if queue.isEmpty, rank[node.id] == nil {
                rank[node.id] = 0
                queue.append(node.id)
            }
            while !queue.isEmpty {
                let id = queue.removeFirst()
                for edge in outgoing[id] ?? [] where rank[edge.to] == nil {
                    rank[edge.to] = (rank[id] ?? 0) + 1
                    queue.append(edge.to)
                }
            }
        }

        let grouped = Dictionary(grouping: diagram.nodes.enumerated().map { $0 }, by: { entry in
            diagram.edges.isEmpty ? entry.offset / 4 : rank[entry.element.id, default: 0]
        })
        let rows = grouped.values.map(\.count).max() ?? 1
        let columns = (grouped.keys.max() ?? 0) + 1
        let laneCount = diagram.edges.filter { rank[$0.to, default: 0] <= rank[$0.from, default: 0] }.count
        let top = CGFloat(24 + laneCount * 22)
        let rowStride: CGFloat = 136
        let columnStride: CGFloat = 324

        var frames: [String: CGRect] = [:]
        for (column, entries) in grouped {
            let centering = CGFloat(rows - entries.count) * rowStride / 2
            for (row, entry) in entries.enumerated() {
                let origin = CGPoint(x: 38 + CGFloat(column) * columnStride, y: top + centering + CGFloat(row) * rowStride)
                frames[entry.element.id] = CGRect(origin: origin, size: Self.nodeSize)
            }
        }
        self.frames = frames
        size = CGSize(width: CGFloat(columns - 1) * columnStride + Self.nodeSize.width + 95,
                      height: top + CGFloat(rows - 1) * rowStride + Self.nodeSize.height + 30)
        var returnLane = 0
        links = diagram.edges.enumerated().compactMap { index, edge in
            guard let from = frames[edge.from], let to = frames[edge.to] else { return nil }
            let start = CGPoint(x: from.maxX, y: from.midY)
            let end = CGPoint(x: to.minX, y: to.midY)
            let path: Path
            let label: CGPoint
            if end.x > start.x {
                let bend = start.x + min(75, (end.x - start.x) / 2)
                path = Path { line in
                    line.move(to: start)
                    line.addLine(to: CGPoint(x: bend, y: start.y))
                    line.addLine(to: CGPoint(x: bend, y: end.y))
                    line.addLine(to: end)
                }
                label = CGPoint(x: bend, y: (start.y + end.y) / 2 - 11)
            } else {
                let lane = top - CGFloat(16 + returnLane * 22)
                returnLane += 1
                path = Path { line in
                    line.move(to: start)
                    line.addLines([
                        start, CGPoint(x: start.x + 20, y: start.y), CGPoint(x: start.x + 20, y: lane),
                        CGPoint(x: end.x - 20, y: lane), CGPoint(x: end.x - 20, y: end.y), end
                    ])
                }
                label = CGPoint(x: (start.x + end.x) / 2, y: lane - 10)
            }
            let arrow = Path { triangle in
                triangle.move(to: end)
                triangle.addLine(to: CGPoint(x: end.x - 8, y: end.y - 4))
                triangle.addLine(to: CGPoint(x: end.x - 8, y: end.y + 4))
                triangle.closeSubpath()
            }
            return Link(id: index, edge: edge, path: path, arrow: arrow, label: label)
        }
    }
}
