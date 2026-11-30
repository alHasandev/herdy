import AppKit
import HerdyCore
import SwiftUI

@MainActor
final class DBRelationshipDiagramState: ObservableObject {
    @Published var diagram: DatabaseRelationshipDiagram?
    @Published var isLoading = false
    @Published var error: String?
    @Published var showsInferred = true
    @Published var selectedTable: String?
    @Published var viewport: DiagramViewport?
    var loadTask: Task<Void, Never>?
}

struct DiagramViewport {
    var scale: CGFloat
    var offset: CGPoint

    func zoomed(to scale: CGFloat, around anchor: CGPoint) -> Self {
        let ratio = scale / self.scale
        return Self(
            scale: scale,
            offset: CGPoint(
                x: anchor.x + (offset.x - anchor.x) * ratio,
                y: anchor.y + (offset.y - anchor.y) * ratio
            )
        )
    }
}

struct DBRelationshipDiagramView: View {
    @ObservedObject var state: DBRelationshipDiagramState
    let refresh: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = state.error, state.diagram?.tables.isEmpty == false {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .lineLimit(2)
                        .help(error)
                    Spacer()
                    Button("Retry", action: refresh)
                }
                .font(.callout)
                .padding(8)
                Divider()
            }

            if let diagram = state.diagram, !diagram.tables.isEmpty {
                DiagramCanvas(layout: DiagramLayout(diagram: diagram), state: state)
            } else if state.isLoading {
                ProgressView("Loading schema…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = state.error {
                ContentUnavailableView {
                    Label("Couldn’t Load Diagram", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Retry", action: refresh)
                }
            } else {
                ContentUnavailableView("No Tables", systemImage: "tablecells", description: Text("There are no tables in this scope."))
            }
        }
        .alert("Couldn’t Export Diagram", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                Toggle("Inferred Relationships", isOn: $state.showsInferred)
                Divider().frame(height: 14)
                legend("Foreign key", dashed: false)
                if state.showsInferred {
                    legend("Inferred", dashed: true)
                }
                Divider().frame(height: 14)
                Button(action: refresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(state.isLoading)
                Menu {
                    ForEach(DiagramExportFormat.allCases) { format in
                        Button(format.title) { export(format) }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(state.diagram?.tables.isEmpty != false || state.isLoading)
                if state.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading schema")
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(8)
        }
        .font(.caption)
        .controlSize(.small)
    }

    @MainActor
    private func export(_ format: DiagramExportFormat) {
        guard let diagram = state.diagram, !diagram.tables.isEmpty else { return }
        let showsInferred = state.showsInferred
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "ER Diagram.\(format.rawValue)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try Self.exportData(for: diagram, as: format, showsInferred: showsInferred, colorScheme: colorScheme)
            try data.write(to: url, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
    }

    @MainActor
    static func exportData(
        for diagram: DatabaseRelationshipDiagram,
        as format: DiagramExportFormat,
        showsInferred: Bool,
        colorScheme: ColorScheme
    ) throws -> Data {
        if format == .markdown {
            return Data(diagram.mermaidMarkdown(showsInferred: showsInferred).utf8)
        }
        let layout = DiagramLayout(diagram: diagram)
        let content = DiagramContent(layout: layout, showsInferred: showsInferred)
            .background(Color(nsColor: .underPageBackgroundColor))
            .environment(\.colorScheme, colorScheme)
        return try DiagramExport.render(content, as: format, size: layout.size)
    }

    private func legend(_ title: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4))
                path.addLine(to: CGPoint(x: 16, y: 4))
            }
            .stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [4, 3] : []))
            .frame(width: 16, height: 8)
            .accessibilityHidden(true)
            Text(title)
        }
    }
}

private struct DiagramCanvas: View {
    let layout: DiagramLayout
    @ObservedObject var state: DBRelationshipDiagramState
    @GestureState private var drag: CGSize = .zero
    @GestureState private var magnification: MagnifyGesture.Value?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let base = state.viewport ?? fitted(layout.size, in: size)
            let minimumScale = min(0.15, fitted(layout.size, in: size).scale)
            let viewport = magnified(base, minimumScale: minimumScale, size: size)

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color(nsColor: .underPageBackgroundColor))
                    .onTapGesture { state.selectedTable = nil }
                DiagramContent(layout: layout, showsInferred: state.showsInferred, selectedTable: state.selectedTable) {
                    state.selectedTable = state.selectedTable == $0 ? nil : $0
                }
                .scaleEffect(viewport.scale, anchor: .topLeading)
                .offset(x: viewport.offset.x + drag.width, y: viewport.offset.y + drag.height)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .updating($drag) { value, drag, _ in drag = value.translation }
                    .onEnded { value in
                        state.viewport = DiagramViewport(
                            scale: base.scale,
                            offset: CGPoint(x: base.offset.x + value.translation.width, y: base.offset.y + value.translation.height)
                        )
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .updating($magnification) { value, magnification, _ in magnification = value }
                    .onEnded { value in
                        state.viewport = zoom(base, by: value.magnification, anchor: value.startAnchor, minimumScale: minimumScale, size: size)
                    }
            )
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    Button {
                        state.viewport = zoom(base, by: 0.8, anchor: .center, minimumScale: minimumScale, size: size)
                    } label: {
                        Image(systemName: "minus").accessibilityLabel("Zoom Out")
                    }
                    .disabled(base.scale <= minimumScale)
                    Text(Double(viewport.scale).formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .frame(minWidth: 36)
                    Button {
                        state.viewport = zoom(base, by: 1.25, anchor: .center, minimumScale: minimumScale, size: size)
                    } label: {
                        Image(systemName: "plus").accessibilityLabel("Zoom In")
                    }
                    .disabled(base.scale >= 2)
                    Button("Fit Diagram") { state.viewport = nil }
                }
                .font(.caption)
                .controlSize(.small)
                .padding(6)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(10)
            }
        }
    }

    private func fitted(_ content: CGSize, in size: CGSize) -> DiagramViewport {
        let scale = min(1, max(1, size.width - 32) / content.width, max(1, size.height - 48) / content.height)
        return DiagramViewport(
            scale: scale,
            offset: CGPoint(x: (size.width - content.width * scale) / 2, y: (size.height - content.height * scale) / 2)
        )
    }

    private func magnified(_ viewport: DiagramViewport, minimumScale: CGFloat, size: CGSize) -> DiagramViewport {
        guard let magnification else { return viewport }
        return zoom(viewport, by: magnification.magnification, anchor: magnification.startAnchor, minimumScale: minimumScale, size: size)
    }

    private func zoom(_ viewport: DiagramViewport, by multiplier: CGFloat, anchor: UnitPoint, minimumScale: CGFloat, size: CGSize) -> DiagramViewport {
        viewport.zoomed(
            to: min(2, max(minimumScale, viewport.scale * multiplier)),
            around: CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
        )
    }
}

private struct DiagramContent: View {
    let layout: DiagramLayout
    let showsInferred: Bool
    var selectedTable: String? = nil
    var selectTable: ((String) -> Void)? = nil

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                drawLinks(in: context)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(layout.cards) { card in
                tableCard(card)
                    .position(x: card.frame.midX, y: card.frame.midY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func tableCard(_ card: DiagramLayout.Card) -> some View {
        let isSelected = selectedTable == card.id
        if let selectTable {
            Button {
                selectTable(card.id)
            } label: {
                cardContent(card, isSelected: isSelected)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            cardContent(card, isSelected: isSelected)
        }
    }

    private func cardContent(_ card: DiagramLayout.Card, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(card.id, systemImage: "tablecells")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .help(card.id)
                .padding(.horizontal, 10)
                .frame(height: DiagramLayout.headerHeight)
            ForEach(card.table.columns) { column in
                let keys = [
                    column.isPrimaryKey ? "PK" : nil,
                    card.foreignKeyColumns.contains(column.name) ? "FK" : nil
                ].compactMap { $0 }.joined(separator: " ")
                HStack(spacing: 6) {
                    if !keys.isEmpty {
                        Text(keys)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    Text(column.name).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 4)
                    Text(column.dataType)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 10)
                .frame(height: DiagramLayout.rowHeight)
                .help("\(column.name) · \(column.dataType)")
            }
            ForEach(Array(card.externalLinks.enumerated()), id: \.offset) { _, link in
                let label = externalLabel(link)
                Label(label, systemImage: "arrow.up.right")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: DiagramLayout.rowHeight)
                    .help(label)
            }
        }
        .padding(.bottom, DiagramLayout.bottomPadding)
        .frame(width: card.frame.width, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.4), lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    private func externalLabel(_ link: DatabaseRelationshipDiagram.Relationship) -> String {
        let columns = link.columns.map(\.target).joined(separator: ", ")
        let source = link.columns.map(\.source).joined(separator: ", ")
        return "\(source) → \(link.targetScope).\(link.targetTable)(\(columns))"
    }

    private func drawLinks(in context: GraphicsContext) {
        let visibleLinks = layout.links.filter { showsInferred || !$0.inferred }
        for link in visibleLinks where selectedTable == nil || !link.touches(selectedTable) {
            stroke(link, in: context, highlighted: false)
        }
        for link in visibleLinks where link.touches(selectedTable) {
            stroke(link, in: context, highlighted: true)
        }
    }

    private func stroke(_ link: DiagramLayout.Link, in context: GraphicsContext, highlighted: Bool) {
        let color = highlighted ? Color.accentColor : Color.secondary.opacity(selectedTable == nil ? 0.75 : 0.26)
        context.stroke(
            link.path,
            with: .color(color),
            style: StrokeStyle(lineWidth: highlighted ? 2 : 1.25, lineJoin: .round, dash: link.inferred ? [5, 4] : [])
        )
        context.stroke(link.arrow, with: .color(color), lineWidth: highlighted ? 2 : 1.25)
    }
}

private struct DiagramLayout {
    typealias Relationship = DatabaseRelationshipDiagram.Relationship

    static let headerHeight: CGFloat = 32
    static let rowHeight: CGFloat = 22
    static let bottomPadding: CGFloat = 6
    private static let columnGap: CGFloat = 100

    struct Card: Identifiable {
        let table: TableStructure
        let frame: CGRect
        let externalLinks: [Relationship]
        let foreignKeyColumns: Set<String>
        let rowIndices: [String: Int]

        var id: String { table.tableName }

        func port(for column: String, onRight: Bool) -> CGPoint? {
            guard let index = rowIndices[column] else { return nil }
            return CGPoint(
                x: onRight ? frame.maxX : frame.minX,
                y: frame.minY + DiagramLayout.headerHeight + (CGFloat(index) + 0.5) * DiagramLayout.rowHeight
            )
        }
    }

    struct Link {
        let source: String
        let target: String
        let inferred: Bool
        let path: Path
        let arrow: Path

        func touches(_ table: String?) -> Bool {
            guard let table else { return false }
            return table == source || table == target
        }
    }

    let size: CGSize
    let cards: [Card]
    let links: [Link]

    init(diagram: DatabaseRelationshipDiagram) {
        let tableNames = Set(diagram.tables.map(\.tableName))
        let external = Dictionary(grouping: diagram.relationships.filter {
            !$0.isWithinScope || !tableNames.contains($0.targetTable)
        }, by: \.sourceTable)
        let columnsPerRow = max(1, Int(ceil(sqrt(Double(diagram.tables.count)))))
        let width: CGFloat = 310
        let columnGap = Self.columnGap
        let rowGap: CGFloat = 66
        let margin: CGFloat = 64

        var cards: [Card] = []
        var top = margin
        for start in stride(from: 0, to: diagram.tables.count, by: columnsPerRow) {
            let end = min(start + columnsPerRow, diagram.tables.count)
            var tallest: CGFloat = 0
            for (column, table) in diagram.tables[start..<end].enumerated() {
                let references = external[table.tableName] ?? []
                let height = Self.headerHeight + CGFloat(table.columns.count + references.count) * Self.rowHeight + Self.bottomPadding
                cards.append(Card(
                    table: table,
                    frame: CGRect(x: margin + CGFloat(column) * (width + columnGap), y: top, width: width, height: height),
                    externalLinks: references,
                    foreignKeyColumns: Set(table.foreignKeys.flatMap(\.columns)),
                    rowIndices: Dictionary(uniqueKeysWithValues: table.columns.enumerated().map { ($0.element.name, $0.offset) })
                ))
                tallest = max(tallest, height)
            }
            top += tallest + rowGap
        }
        self.cards = cards
        size = CGSize(
            width: 2 * margin + CGFloat(columnsPerRow) * width + CGFloat(columnsPerRow - 1) * columnGap,
            height: max(1, top - rowGap + margin)
        )

        let cardsByName = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        links = diagram.relationships.flatMap { relationship -> [Link] in
            guard relationship.isWithinScope,
                  let source = cardsByName[relationship.sourceTable],
                  let target = cardsByName[relationship.targetTable] else { return [] }
            return relationship.columns.enumerated().compactMap { index, pair in
                Self.makeLink(relationship, pair: pair, laneIndex: index, source: source, target: target, cards: cards)
            }
        }
    }

    private static func makeLink(
        _ relationship: Relationship,
        pair: Relationship.ColumnPair,
        laneIndex: Int,
        source: Card,
        target: Card,
        cards: [Card]
    ) -> Link? {
        let sameColumn = source.frame.midX == target.frame.midX
        let sourceOnRight = source.frame.midX <= target.frame.midX
        let targetOnRight = sameColumn || !sourceOnRight

        guard let start = source.port(for: pair.source, onRight: sourceOnRight),
              let end = target.port(for: pair.target, onRight: targetOnRight) else { return nil }

        let sourceDirection: CGFloat = sourceOnRight ? 1 : -1
        let targetDirection: CGFloat = targetOnRight ? 1 : -1
        let path: Path
        if sameColumn || abs(end.x - start.x) <= columnGap {
            let reach: CGFloat = sameColumn ? (start == end ? 30 : 24) : columnGap * 0.4
            path = Path { path in
                path.move(to: start)
                path.addCurve(
                    to: end,
                    control1: CGPoint(x: start.x + sourceDirection * reach, y: start == end ? start.y - 20 : start.y),
                    control2: CGPoint(x: end.x + targetDirection * reach, y: start == end ? end.y + 20 : end.y)
                )
            }
        } else {
            let spacing = CGFloat(laneIndex % 6) * 4
            let departureX = start.x + sourceDirection * (16 + spacing)
            let arrivalX = end.x + targetDirection * (16 + spacing)
            let horizontalSpan = min(departureX, arrivalX)...max(departureX, arrivalX)
            let laneY = closestClearLane(
                to: (start.y + end.y) / 2,
                spanning: horizontalSpan,
                clearance: 12 + spacing,
                cards: cards
            )
            path = roundedPath(through: [
                start,
                CGPoint(x: departureX, y: start.y),
                CGPoint(x: departureX, y: laneY),
                CGPoint(x: arrivalX, y: laneY),
                CGPoint(x: arrivalX, y: end.y),
                end
            ])
        }
        let arrow = Path {
            let outerX = end.x + (targetOnRight ? 6 : -6)
            $0.move(to: CGPoint(x: outerX, y: end.y - 3))
            $0.addLine(to: end)
            $0.addLine(to: CGPoint(x: outerX, y: end.y + 3))
        }
        return Link(
            source: source.id,
            target: target.id,
            inferred: relationship.kind == .inferred,
            path: path,
            arrow: arrow
        )
    }

    private static func closestClearLane(
        to preferredY: CGFloat,
        spanning horizontalSpan: ClosedRange<CGFloat>,
        clearance: CGFloat,
        cards: [Card]
    ) -> CGFloat {
        let blocked = cards
            .filter { $0.frame.minX < horizontalSpan.upperBound && $0.frame.maxX > horizontalSpan.lowerBound }
            .map { ($0.frame.minY - clearance)...($0.frame.maxY + clearance) }
            .sorted { $0.lowerBound < $1.lowerBound }

        // Merge overlapping blocked bands before choosing the closest available gutter.
        var band: ClosedRange<CGFloat>?
        for next in blocked {
            if let current = band {
                if current.overlaps(next) {
                    band = current.lowerBound...max(current.upperBound, next.upperBound)
                    continue
                }
                if current.contains(preferredY) {
                    break
                }
            }
            band = next
        }
        guard let band, band.contains(preferredY) else { return preferredY }
        return preferredY - band.lowerBound <= band.upperBound - preferredY ? band.lowerBound : band.upperBound
    }

    private static func roundedPath(through waypoints: [CGPoint]) -> Path {
        var points: [CGPoint] = []
        for point in waypoints where points.last != point {
            points.append(point)
        }
        return Path { path in
            guard points.count >= 2, let first = points.first, let last = points.last else { return }
            path.move(to: first)
            for index in 1..<(points.count - 1) {
                let previous = points[index - 1]
                let corner = points[index]
                let next = points[index + 1]
                guard !(previous.x == corner.x && corner.x == next.x),
                      !(previous.y == corner.y && corner.y == next.y) else { continue }
                let incoming = hypot(previous.x - corner.x, previous.y - corner.y)
                let outgoing = hypot(next.x - corner.x, next.y - corner.y)
                let radius = min(9, incoming / 2, outgoing / 2)
                let entry = CGPoint(
                    x: corner.x + (previous.x - corner.x) * radius / incoming,
                    y: corner.y + (previous.y - corner.y) * radius / incoming
                )
                let exit = CGPoint(
                    x: corner.x + (next.x - corner.x) * radius / outgoing,
                    y: corner.y + (next.y - corner.y) * radius / outgoing
                )
                path.addLine(to: entry)
                path.addQuadCurve(to: exit, control: corner)
            }
            path.addLine(to: last)
        }
    }
}
