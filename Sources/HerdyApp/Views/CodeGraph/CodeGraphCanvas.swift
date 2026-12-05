import HerdyCore
import SwiftUI

struct CodeGraphCanvas: View {
    let graph: CodeCallGraph
    @Binding var selection: CodeGraphSymbol?
    let focus: (CodeGraphSymbol) -> Void

    @State private var viewport: DiagramViewport?
    @GestureState private var drag: CGSize = .zero
    @GestureState private var magnify: MagnifyGesture.Value?

    var body: some View {
        GeometryReader { geometry in
            let layout = CallLayout(graph)
            let fitted = fittedViewport(layout.size, in: geometry.size)
            let base = viewport ?? fitted
            let current = magnify.map {
                zoom(base, by: $0.magnification, at: $0.startAnchor, in: geometry.size, minimum: fitted.scale)
            } ?? base

            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                diagram(layout)
                    .scaleEffect(current.scale, anchor: .topLeading)
                    .offset(x: current.offset.x + drag.width, y: current.offset.y + drag.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .updating($drag) { value, offset, _ in offset = value.translation }
                    .onEnded { value in
                        viewport = DiagramViewport(
                            scale: base.scale,
                            offset: CGPoint(x: base.offset.x + value.translation.width, y: base.offset.y + value.translation.height)
                        )
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($magnify) { value, gesture, _ in gesture = value }
                    .onEnded { value in
                        viewport = zoom(base, by: value.magnification, at: value.startAnchor, in: geometry.size, minimum: fitted.scale)
                    }
            )
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8) {
                    Text("Callers")
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Text("Focus")
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    Text("Callees")
                    if layout.isRecursive {
                        Text("· Recursive call")
                    }
                    if !layout.tables.isEmpty {
                        Label(layout.tablesAreTruncated
                              ? "First \(CodeCallGraph.diagramTableLimit) tables" : "Detected tables", systemImage: "tablecells")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                .padding(8)
                .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomTrailing) {
                controls(base: base, current: current, fitted: fitted, size: geometry.size)
            }
        }
    }

    @MainActor
    static func exportData(for graph: CodeCallGraph, as format: DiagramExportFormat, colorScheme: ColorScheme) throws -> Data {
        if format == .markdown {
            return Data(graph.mermaidMarkdown().utf8)
        }
        let layout = CallLayout(graph)
        let canvas = CodeGraphCanvas(graph: graph, selection: .constant(graph.focus), focus: { _ in })
        let margin: CGFloat = 16
        let titleHeight: CGFloat = 32
        let size = CGSize(width: layout.size.width + margin * 2, height: layout.size.height + titleHeight + margin * 2)
        let content = VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: graph.focus.displayName)
                .font(.headline)
                .lineLimit(1)
                .frame(width: layout.size.width, height: titleHeight, alignment: .topLeading)
            canvas.diagram(layout)
        }
        .padding(margin)
        .background(Color(nsColor: .underPageBackgroundColor))
        .environment(\.colorScheme, colorScheme)
        return try DiagramExport.render(content, as: format, size: size)
    }

    private func diagram(_ layout: CallLayout) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for edge in layout.edges {
                    drawArrow(edge, in: context)
                }
                if layout.isRecursive {
                    drawRecursion(above: layout.center, in: context)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(layout.cards) { card in
                node(card).position(card.position)
            }
            ForEach(layout.tables) { card in
                tableNode(card).position(card.position)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    private func tableNode(_ card: CallLayout.TableCard) -> some View {
        let table = card.table
        let sources = card.sources.map(\.name).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 3) {
            Label(table.name, systemImage: "tablecells")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            Text(table.connection.map { "Connection · \($0)" } ?? "Database Table")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(width: CallLayout.cardWidth, height: CallLayout.cardHeight, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(0.6)) }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Referenced by \(sources)")
        .help([table.name, table.connection, sources].compactMap { $0 }.joined(separator: " · "))
    }

    private func node(_ card: CallLayout.Card) -> some View {
        let symbol = card.symbol
        let isSelected = selection?.id == symbol.id
        return Button {
            selection = symbol
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: symbol.displayName)
                    .font(.callout.weight(card.role == .focus ? .bold : .semibold))
                    .lineLimit(1)
                Text(symbol.path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .frame(width: CallLayout.cardWidth, height: CallLayout.cardHeight, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isSelected || card.role == .focus ? Color.accentColor : .secondary.opacity(0.35),
                                  lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { focus(symbol) })
        .onKeyPress(.return) {
            focus(symbol)
            return .handled
        }
        .contextMenu {
            Button("Focus Symbol") { focus(symbol) }
        }
        .accessibilityLabel("\(card.role.rawValue), \(symbol.displayName), \(symbol.path)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Focus Symbol") { focus(symbol) }
        .help("\(symbol.displayName) · \(symbol.path)")
    }

    private func controls(base: DiagramViewport, current: DiagramViewport, fitted: DiagramViewport, size: CGSize) -> some View {
        HStack(spacing: 7) {
            Button {
                viewport = zoom(base, by: 0.8, at: .center, in: size, minimum: fitted.scale)
            } label: {
                Image(systemName: "minus").accessibilityLabel("Zoom Out")
            }
            .disabled(base.scale <= fitted.scale)
            Text(Double(current.scale).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
            Button {
                viewport = zoom(base, by: 1.25, at: .center, in: size, minimum: fitted.scale)
            } label: {
                Image(systemName: "plus").accessibilityLabel("Zoom In")
            }
            .disabled(base.scale >= 2)
            Button("Fit Graph") { viewport = nil }
        }
        .font(.caption)
        .controlSize(.small)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        .padding(8)
    }

    private func fittedViewport(_ content: CGSize, in size: CGSize) -> DiagramViewport {
        let scale = max(0.05, min(1, (size.width - 24) / content.width, (size.height - 78) / content.height))
        return DiagramViewport(
            scale: scale,
            offset: CGPoint(x: (size.width - content.width * scale) / 2, y: (size.height - content.height * scale) / 2)
        )
    }

    private func zoom(_ base: DiagramViewport, by factor: CGFloat, at anchor: UnitPoint, in size: CGSize, minimum: CGFloat) -> DiagramViewport {
        base.zoomed(
            to: max(minimum, min(2, base.scale * factor)),
            around: CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
        )
    }

    private func drawArrow(_ edge: CallLayout.Edge, in context: GraphicsContext) {
        let start = edge.from
        let end = edge.to
        var path = Path()
        path.move(to: start)
        if let gutter = edge.gutter {
            let entry = CGPoint(x: start.x + 18, y: gutter)
            let exit = CGPoint(x: end.x - 24, y: gutter)
            path.addCurve(to: entry, control1: CGPoint(x: entry.x, y: start.y), control2: CGPoint(x: start.x, y: gutter))
            path.addLine(to: exit)
            path.addCurve(to: end, control1: CGPoint(x: end.x, y: gutter), control2: CGPoint(x: exit.x, y: end.y))
        } else {
            let midpoint = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: midpoint, y: start.y), control2: CGPoint(x: midpoint, y: end.y))
        }
        let color = edge.isTableReference ? Color.accentColor : .secondary
        context.stroke(path, with: .color(color), style: StrokeStyle(
            lineWidth: 1.4, lineCap: .round, lineJoin: .round, dash: edge.isTableReference ? [4, 3] : []
        ))
        path = Path()
        path.move(to: CGPoint(x: end.x - 8, y: end.y - 4))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - 8, y: end.y + 4))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }

    private func drawRecursion(above center: CGPoint, in context: GraphicsContext) {
        let top = center.y - CallLayout.cardHeight / 2
        let end = CGPoint(x: center.x - 20, y: top - 2)
        var path = Path()
        path.move(to: CGPoint(x: center.x + 20, y: top - 2))
        path.addCurve(
            to: end,
            control1: CGPoint(x: center.x + 34, y: top - 44),
            control2: CGPoint(x: center.x - 34, y: top - 44)
        )
        path.move(to: CGPoint(x: end.x + 5, y: end.y - 8))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - 4, y: end.y - 6))
        context.stroke(path, with: .color(.secondary), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }
}

private struct CallLayout {
    enum Role: String {
        case caller = "Caller"
        case focus = "Focus"
        case callee = "Callee"
    }

    struct Card: Identifiable {
        let symbol: CodeGraphSymbol
        let role: Role
        let position: CGPoint
        var id: String { "\(role.rawValue):\(symbol.id)" }
    }

    struct Edge {
        let from: CGPoint
        let to: CGPoint
        var isTableReference = false
        var gutter: CGFloat?
    }

    struct TableCard: Identifiable {
        let table: CodeGraphTable
        let sources: [CodeGraphSymbol]
        let position: CGPoint
        var id: CodeGraphTable { table }
    }

    static let cardWidth: CGFloat = 194
    static let cardHeight: CGFloat = 43
    let size: CGSize
    let center: CGPoint
    let isRecursive: Bool
    let cards: [Card]
    let edges: [Edge]
    let tables: [TableCard]
    let tablesAreTruncated: Bool

    init(_ graph: CodeCallGraph) {
        let callers = graph.callers.symbols.filter { $0.id != graph.focus.id }
        let callees = graph.callees.symbols.filter { $0.id != graph.focus.id }
        let isRecursive = callers.count != graph.callers.symbols.count || callees.count != graph.callees.symbols.count
        let rowSpacing: CGFloat = 54
        let callWidth: CGFloat = 750
        let tables = graph.diagramTables
        let visibleTables = tables.prefix(CodeCallGraph.diagramTableLimit)
        let references = Dictionary(grouping: graph.tableReferences, by: \.table)
        let height = max(144, CGFloat(max(callers.count, callees.count, visibleTables.count)) * rowSpacing)
        let center = CGPoint(x: callWidth / 2, y: height / 2 + (isRecursive ? 8 : 0))

        func lane(_ symbols: [CodeGraphSymbol], at x: CGFloat, role: Role) -> [Card] {
            let top = height / 2 - CGFloat(symbols.count - 1) * rowSpacing / 2
            return symbols.enumerated().map { offset, symbol in
                Card(symbol: symbol, role: role, position: CGPoint(x: x, y: top + CGFloat(offset) * rowSpacing))
            }
        }

        func edge(_ start: CGPoint, _ end: CGPoint) -> Edge {
            Edge(
                from: CGPoint(x: start.x + Self.cardWidth / 2 + 2, y: start.y),
                to: CGPoint(x: end.x - Self.cardWidth / 2 - 2, y: end.y)
            )
        }

        let left = lane(callers, at: 104, role: .caller)
        let right = lane(callees, at: callWidth - 104, role: .callee)
        let focus = Card(symbol: graph.focus, role: .focus, position: center)
        let sources = Dictionary(uniqueKeysWithValues: ([focus] + right).map { ($0.symbol.id, $0) })
        let tableTop = height / 2 - CGFloat(visibleTables.count - 1) * rowSpacing / 2
        let tableCards = visibleTables.enumerated().map { offset, table in
            TableCard(
                table: table,
                sources: (references[table] ?? []).compactMap { sources[$0.symbolID]?.symbol },
                position: CGPoint(x: callWidth + 145, y: tableTop + CGFloat(offset) * rowSpacing)
            )
        }
        let needsGutter = !right.isEmpty && tableCards.contains { $0.sources.contains(graph.focus) }
        let tableEdges = tableCards.flatMap { table in
            table.sources.compactMap { symbol -> Edge? in
                guard let source = sources[symbol.id] else { return nil }
                var connection = edge(source.position, table.position)
                connection.isTableReference = true
                if source.role == .focus && needsGutter {
                    connection.gutter = height + 8
                }
                return connection
            }
        }
        self.size = CGSize(width: tableCards.isEmpty ? callWidth : callWidth + 249,
                           height: needsGutter ? height + 22 : height)
        self.center = center
        self.isRecursive = isRecursive
        self.cards = left + [focus] + right
        self.edges = left.map { edge($0.position, center) } + right.map { edge(center, $0.position) } + tableEdges
        self.tables = tableCards
        self.tablesAreTruncated = tables.count > visibleTables.count
    }
}
