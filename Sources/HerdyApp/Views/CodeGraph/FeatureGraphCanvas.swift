import HerdyCore
import SwiftUI

struct FeatureGraphCanvas: View {
    private let diagram: FlowCanvasDiagram
    private let language: FeatureGraphLanguage
    @Binding var selection: String?
    private let canDrillDown: Bool
    private let drillDown: @MainActor (String) -> Void
    private let interactive: Bool

    @State private var scale: CGFloat?
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    @GestureState private var magnification: CGFloat = 1

    init(branch: FeatureGraphBranch, language: FeatureGraphLanguage, selection: Binding<String?>,
         canDrillDown: Bool, drillDown: @escaping @MainActor (String) -> Void) {
        let diagram = branch.diagram
        let kinds = branch.flowchartNodeKinds
        self.diagram = FlowCanvasDiagram(
            nodes: diagram.nodes.map {
                .init(id: $0.id, title: $0.title.text(language), inferred: $0.inferred, kind: kinds[$0.id])
            },
            edges: diagram.edges.map { .init(from: $0.from, to: $0.to, label: $0.displayLabel(in: language), inferred: $0.inferred) }
        )
        self.language = language
        _selection = selection
        self.canDrillDown = canDrillDown
        self.drillDown = drillDown
        interactive = true
    }

    init(flowchart: AssistantFlowchart, selection: Binding<String?> = .constant(nil), interactive: Bool = true) {
        let kinds = flowchart.resolvedNodeKinds
        diagram = FlowCanvasDiagram(
            nodes: flowchart.nodes.map {
                .init(id: $0.id, title: $0.label, inferred: false, kind: kinds[$0.id])
            },
            edges: flowchart.edges.map { .init(from: $0.from, to: $0.to, label: $0.label ?? "", inferred: false) }
        )
        language = .english
        _selection = selection
        canDrillDown = false
        drillDown = { _ in }
        self.interactive = interactive
    }

    var body: some View {
        if interactive {
            navigableCanvas
        } else {
            GeometryReader { geometry in
                let layout = FeatureFlowLayout(diagram)
                let scale = min(1, geometry.size.width / layout.size.width, geometry.size.height / layout.size.height)
                content(layout, interactive: false)
                    .scaleEffect(scale, anchor: .topLeading)
            }
            .clipped()
            .accessibilityHidden(true)
        }
    }

    private var navigableCanvas: some View {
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
        _ branch: FeatureGraphBranch, language: FeatureGraphLanguage = .english,
        format: DiagramExportFormat, colorScheme: ColorScheme, stale: Bool
    ) throws -> Data {
        let diagram = branch.diagram
        let warning = language == .indonesian
            ? "Kode sumber berubah. Periksa kembali rujukannya."
            : "Source changed. Verify references."
        let title = diagram.title.text(language)
        let limitation = diagram.limitation.text(language)
        if format == .markdown {
            let note = stale ? "> \(warning)\n\n" : ""
            let detail = limitation.isEmpty ? "" : "\(markdownText(limitation))\n\n"
            return Data(("# \(markdownText(title))\n\n" + note + detail + branch.mermaidMarkdown(language: language)).utf8)
        }

        let view = FeatureGraphCanvas(branch: branch, language: language, selection: .constant(nil), canDrillDown: false) { _ in }
        let layout = FeatureFlowLayout(view.diagram)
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
                let label = link.edge.label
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

    private func nodeCard(_ node: FlowCanvasDiagram.Node, interactive: Bool) -> some View {
        let title = node.title
        let action = language == .indonesian ? "Jelajahi" : "Explore"
        let shape = FlowCanvasNodeShape(kind: node.kind)
        let border: Color = selection == node.id ? .accentColor : .secondary.opacity(0.45)
        return HStack(spacing: 4) {
            if interactive {
                Button { selection = node.id } label: { nodeTitle(node) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == node.id ? .isSelected : [])
                    .accessibilityHint(node.kind == .decision ? Text("Decision") : Text(""))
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
        .background(Color(nsColor: .controlBackgroundColor), in: shape)
        .overlay {
            shape.stroke(border, lineWidth: selection == node.id ? 2 : 1)
                .allowsHitTesting(false)
        }
        .overlay {
            GeometryReader { geometry in
                shape.details(in: CGRect(origin: .zero, size: geometry.size)).stroke(border, lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }

    private func nodeTitle(_ node: FlowCanvasDiagram.Node) -> some View {
        let maxWidth: CGFloat?
        switch node.kind {
        case .decision: maxWidth = FeatureFlowLayout.nodeSize.width * 0.54
        case .connector: maxWidth = FeatureFlowLayout.nodeSize.height * 0.5
        case .inputOutput, .subprocess: maxWidth = FeatureFlowLayout.nodeSize.width * 0.76
        default: maxWidth = nil
        }
        let centersTitle = node.kind == .decision || node.kind == .terminator || node.kind == .connector
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: node.title)
                .font(.callout.weight(.semibold))
                .lineLimit(node.kind == .connector ? 2 : (node.kind == .decision ? 3 : 4))
                .minimumScaleFactor(maxWidth == nil ? 1 : 0.75)
                .frame(maxWidth: maxWidth)
            if node.inferred {
                Label(language.inference, systemImage: "sparkle.magnifyingglass")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(centersTitle ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: centersTitle ? .center : .leading)
        .contentShape(Rectangle())
        .help(node.title)
    }
}

private struct FlowCanvasNodeShape: Shape {
    let kind: FlowchartNodeKind?

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .terminator:
            return Path(roundedRect: rect, cornerRadius: rect.height / 2)
        case .decision:
            return polygon([
                CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY)
            ])
        case .inputOutput:
            let slant = rect.width * 0.14
            return polygon([
                CGPoint(x: rect.minX + slant, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                CGPoint(x: rect.maxX - slant, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)
            ])
        case .document:
            let bottom = rect.maxY - rect.height * 0.12
            return Path { path in
                path.move(to: rect.origin)
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: bottom))
                path.addCurve(to: CGPoint(x: rect.minX, y: bottom),
                              control1: CGPoint(x: rect.midX, y: bottom - rect.height * 0.28),
                              control2: CGPoint(x: rect.midX, y: bottom + rect.height * 0.28))
                path.closeSubpath()
            }
        case .database:
            let cap = rect.height * 0.17
            let top = rect.minY + cap
            let bottom = rect.maxY - cap
            return Path { path in
                path.move(to: CGPoint(x: rect.minX, y: top))
                path.addCurve(to: CGPoint(x: rect.maxX, y: top),
                              control1: CGPoint(x: rect.minX, y: rect.minY - cap / 3),
                              control2: CGPoint(x: rect.maxX, y: rect.minY - cap / 3))
                path.addLine(to: CGPoint(x: rect.maxX, y: bottom))
                path.addCurve(to: CGPoint(x: rect.minX, y: bottom),
                              control1: CGPoint(x: rect.maxX, y: rect.maxY + cap / 3),
                              control2: CGPoint(x: rect.minX, y: rect.maxY + cap / 3))
                path.closeSubpath()
            }
        case .connector:
            let radius = connectorDiameter(in: rect) / 2
            return Path(ellipseIn: CGRect(x: rect.midX - radius, y: rect.midY - radius,
                                          width: radius * 2, height: radius * 2))
        case .process, .subprocess:
            return Path(rect)
        case nil:
            return Path(roundedRect: rect, cornerRadius: 8)
        }
    }

    func horizontalInset(in rect: CGRect) -> CGFloat {
        switch kind {
        case .inputOutput: return rect.width * 0.07
        case .connector: return (rect.width - connectorDiameter(in: rect)) / 2
        default: return 0
        }
    }

    func details(in rect: CGRect) -> Path {
        switch kind {
        case .subprocess:
            return Path { path in
                for x in [rect.minX + 14, rect.maxX - 14] {
                    path.move(to: CGPoint(x: x, y: rect.minY))
                    path.addLine(to: CGPoint(x: x, y: rect.maxY))
                }
            }
        case .database:
            let top = rect.minY + rect.height * 0.17
            let curve = top + rect.height * 0.22
            return Path { path in
                path.move(to: CGPoint(x: rect.minX, y: top))
                path.addCurve(to: CGPoint(x: rect.maxX, y: top),
                              control1: CGPoint(x: rect.minX, y: curve),
                              control2: CGPoint(x: rect.maxX, y: curve))
            }
        default:
            return Path()
        }
    }

    private func polygon(_ points: [CGPoint]) -> Path {
        Path { path in
            path.addLines(points)
            path.closeSubpath()
        }
    }

    private func connectorDiameter(in rect: CGRect) -> CGFloat {
        min(rect.width, rect.height) * 0.64
    }
}

private struct FlowCanvasDiagram {
    struct Node: Identifiable {
        let id: String
        let title: String
        let inferred: Bool
        let kind: FlowchartNodeKind?
    }

    struct Edge {
        let from: String
        let to: String
        let label: String
        let inferred: Bool
    }

    let nodes: [Node]
    let edges: [Edge]
}

private struct FeatureFlowLayout {
    struct Link: Identifiable {
        let id: Int
        let edge: FlowCanvasDiagram.Edge
        let path: Path
        let arrow: Path
        let label: CGPoint
    }

    static let nodeSize = CGSize(width: 186, height: 92)
    let size: CGSize
    let frames: [String: CGRect]
    let links: [Link]

    init(_ diagram: FlowCanvasDiagram) {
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
        let nodesByID = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.id, $0) })
        links = diagram.edges.enumerated().compactMap { index, edge in
            guard let from = frames[edge.from], let to = frames[edge.to] else { return nil }
            let startInset = FlowCanvasNodeShape(kind: nodesByID[edge.from]?.kind).horizontalInset(in: from)
            let endInset = FlowCanvasNodeShape(kind: nodesByID[edge.to]?.kind).horizontalInset(in: to)
            let start = CGPoint(x: from.maxX - startInset, y: from.midY)
            let end = CGPoint(x: to.minX + endInset, y: to.midY)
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
