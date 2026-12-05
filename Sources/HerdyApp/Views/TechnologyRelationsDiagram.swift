import HerdyCore
import SwiftUI

struct TechnologyRelationsDiagram: View {
    private let layout: TechnologyRelationsLayout
    @State private var selectedRelation: SiteStackRelation.ID?

    init(relations: [SiteStackRelation]) {
        layout = TechnologyRelationsLayout(relations: relations)
    }

    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(layout.components) { component in
                    diagram(component)
                }
            }
            .padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func diagram(_ component: TechnologyRelationsLayout.Component) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for link in component.links {
                    let color: Color = selectedRelation == link.id ? .accentColor : .secondary
                    context.stroke(link.path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    context.fill(link.arrow, with: .color(color))
                }
            }
            .accessibilityHidden(true)

            ForEach(component.nodes) { node in
                HStack(spacing: 8) {
                    TechnologyLogo(technology: node.technology)
                    Text(node.technology.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                }
                .padding(.horizontal, 8)
                .frame(width: node.frame.width, height: node.frame.height, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
                .position(x: node.frame.midX, y: node.frame.midY)
            }

            ForEach(component.links) { link in
                relationLabel(link.relation)
                    .position(link.label)
            }
        }
        .frame(width: component.size.width, height: component.size.height)
        .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
    }

    private func relationLabel(_ relation: SiteStackRelation) -> some View {
        let title = "\(relation.source.name) · \(relation.kind.rawValue) · \(relation.target.name)"
        return Button {
            selectedRelation = relation.id
        } label: {
            Text(relation.kind.rawValue)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.separator) }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Show source files for \(title)")
        .accessibilityLabel(title)
        .accessibilityHint("Shows the project files that support this relationship")
        .popover(isPresented: Binding(
            get: { selectedRelation == relation.id },
            set: { if !$0, selectedRelation == relation.id { selectedRelation = nil } }
        )) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(relation.files, id: \.self) { file in
                            Text(file)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(160, CGFloat(relation.files.count) * 22))
            }
            .frame(width: 290, alignment: .leading)
            .padding(12)
        }
    }
}

struct TechnologyRelationsLayout {
    struct Node: Identifiable {
        var id: SiteTechnology.ID { technology.id }
        let technology: SiteTechnology
        let frame: CGRect
    }

    struct Link: Identifiable {
        var id: SiteStackRelation.ID { relation.id }
        let relation: SiteStackRelation
        let path: Path
        let arrow: Path
        let label: CGPoint
        let start: CGPoint
        let end: CGPoint
    }

    struct Component: Identifiable {
        let id: SiteTechnology.ID
        let nodes: [Node]
        let links: [Link]
        let size: CGSize
    }

    let components: [Component]

    init(relations: [SiteStackRelation]) {
        var technologies: [SiteTechnology.ID: SiteTechnology] = [:]
        var neighbors: [SiteTechnology.ID: Set<SiteTechnology.ID>] = [:]
        for relation in relations {
            technologies[relation.source.id] = relation.source
            technologies[relation.target.id] = relation.target
            neighbors[relation.source.id, default: []].insert(relation.target.id)
            neighbors[relation.target.id, default: []].insert(relation.source.id)
        }

        func distances(from root: SiteTechnology.ID) -> [SiteTechnology.ID: Int] {
            var distance = [root: 0]
            var queue = [root]
            var cursor = 0
            while cursor < queue.count {
                let current = queue[cursor]
                for neighbor in neighbors[current, default: []] where distance[neighbor] == nil {
                    distance[neighbor] = distance[current, default: 0] + 1
                    queue.append(neighbor)
                }
                cursor += 1
            }
            return distance
        }

        var visited = Set<SiteTechnology.ID>()
        var components: [Component] = []
        let sortedTechnologies = technologies.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        for technology in sortedTechnologies where !visited.contains(technology.id) {
            var columns = distances(from: technology.id)
            let members = sortedTechnologies.filter { columns[$0.id] != nil }
            visited.formUnion(columns.keys)

            // Place a longest chain across the canvas regardless of arrow direction.
            for member in members.dropFirst() {
                let candidate = distances(from: member.id)
                if (candidate.values.max() ?? 0) > (columns.values.max() ?? 0) {
                    columns = candidate
                }
            }

            let componentRelations = relations.filter { columns[$0.source.id] != nil }
            components.append(Self.makeComponent(id: technology.id, members: members, columns: columns,
                                                 relations: componentRelations))
        }
        self.components = components
    }

    private static func makeComponent(id: SiteTechnology.ID, members: [SiteTechnology],
                                      columns: [SiteTechnology.ID: Int], relations: [SiteStackRelation]) -> Component {
        let nodeSize = CGSize(width: 132, height: 52)
        let inset: CGFloat = 16
        let columnStride: CGFloat = 236
        let rowStride: CGFloat = 112
        let grouped = Dictionary(grouping: members) { columns[$0.id, default: 0] }
        let rowCount = grouped.values.map(\.count).max() ?? 1
        let lastColumn = grouped.keys.max() ?? 0
        let nodes = (0...lastColumn).flatMap { column in
            let technologies = grouped[column, default: []]
            let offset = CGFloat(rowCount - technologies.count) * rowStride / 2
            return technologies.enumerated().map { row, technology in
                let origin = CGPoint(x: inset + CGFloat(column) * columnStride,
                                     y: inset + offset + CGFloat(row) * rowStride)
                return Node(technology: technology, frame: CGRect(origin: origin, size: nodeSize))
            }
        }
        let frames = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.frame) })
        let incident = Dictionary(grouping: relations.flatMap { relation in
            [(relation.source.id, relation.target.id, relation.id), (relation.target.id, relation.source.id, relation.id)]
        }) { $0.0 }
        let parallelLinks = Dictionary(grouping: relations) { [$0.source.id, $0.target.id].sorted() }

        func port(of node: SiteTechnology.ID, toward other: SiteTechnology.ID, for relation: SiteStackRelation.ID) -> CGPoint {
            let frame = frames[node, default: .zero]
            let onRight = columns[other, default: 0] >= columns[node, default: 0]
            let edges = incident[node, default: []].filter {
                (columns[$0.1, default: 0] >= columns[node, default: 0]) == onRight
            }.sorted {
                (frames[$0.1, default: .zero].midY, $0.2) < (frames[$1.1, default: .zero].midY, $1.2)
            }
            let center = CGFloat(edges.count - 1) / 2
            let index = CGFloat(edges.firstIndex { $0.2 == relation } ?? 0)
            let spacing = min(9, 16 / max(1, center))
            return CGPoint(x: onRight ? frame.maxX + 1 : frame.minX - 1,
                           y: frame.midY + (index - center) * spacing)
        }

        var outsideLanes: [Int: Int] = [:]
        let links = relations.map { relation in
            let pair = [relation.source.id, relation.target.id].sorted()
            let parallel = parallelLinks[pair, default: []].sorted { $0.id < $1.id }
            let lane = CGFloat(parallel.firstIndex { $0.id == relation.id } ?? 0) - CGFloat(parallel.count - 1) / 2
            let sourceColumn = columns[relation.source.id, default: 0]
            let targetColumn = columns[relation.target.id, default: 0]
            let sourceFrame = frames[relation.source.id, default: .zero]
            let targetFrame = frames[relation.target.id, default: .zero]
            let verticalDistance = targetFrame.midY - sourceFrame.midY
            let isVertical = sourceColumn == targetColumn && abs(verticalDistance) == rowStride
            var start = port(of: relation.source.id, toward: relation.target.id, for: relation.id)
            var end = port(of: relation.target.id, toward: relation.source.id, for: relation.id)
            if isVertical {
                let x = sourceFrame.midX + lane * 88
                start = CGPoint(x: x, y: verticalDistance > 0 ? sourceFrame.maxY + 1 : sourceFrame.minY - 1)
                end = CGPoint(x: x, y: verticalDistance > 0 ? targetFrame.minY - 1 : targetFrame.maxY + 1)
            }
            let label: CGPoint
            var path = Path()
            path.move(to: start)
            if isVertical {
                path.addLine(to: end)
                label = CGPoint(x: start.x, y: (start.y + end.y) / 2)
            } else if sourceColumn == targetColumn {
                let lane = outsideLanes[sourceColumn, default: 0]
                outsideLanes[sourceColumn] = lane + 1
                let rail = start.x + 18 + CGFloat(lane) * 12
                path.addArc(tangent1End: CGPoint(x: rail, y: start.y), tangent2End: CGPoint(x: rail, y: end.y), radius: 6)
                path.addArc(tangent1End: CGPoint(x: rail, y: end.y), tangent2End: end, radius: 6)
                path.addLine(to: end)
                label = CGPoint(x: rail, y: (start.y + end.y) / 2)
            } else {
                let middle = (start.x + end.x) / 2
                let offset = lane * 20
                label = CGPoint(x: middle, y: (start.y + end.y) / 2 + offset)
                if offset == 0 {
                    path.addCurve(to: end, control1: CGPoint(x: middle, y: start.y),
                                  control2: CGPoint(x: middle, y: end.y))
                } else {
                    // Separate reciprocal labels while keeping the arrow tangent horizontal.
                    let quarter = (middle - start.x) / 2
                    path.addCurve(to: label, control1: CGPoint(x: start.x + quarter, y: start.y),
                                  control2: CGPoint(x: label.x - quarter, y: label.y))
                    path.addCurve(to: end, control1: CGPoint(x: label.x + quarter, y: label.y),
                                  control2: CGPoint(x: end.x - quarter, y: end.y))
                }
            }
            let arrow = Path { triangle in
                triangle.move(to: end)
                if isVertical {
                    let base = end.y + (verticalDistance > 0 ? -8 : 8)
                    triangle.addLine(to: CGPoint(x: end.x - 4, y: base))
                    triangle.addLine(to: CGPoint(x: end.x + 4, y: base))
                } else {
                    let base = end.x + (targetColumn > sourceColumn ? -8 : 8)
                    triangle.addLine(to: CGPoint(x: base, y: end.y - 4))
                    triangle.addLine(to: CGPoint(x: base, y: end.y + 4))
                }
                triangle.closeSubpath()
            }
            return Link(relation: relation, path: path, arrow: arrow, label: label, start: start, end: end)
        }
        let trailingWidth = outsideLanes[lastColumn].map { 56 + CGFloat($0 - 1) * 12 } ?? 0
        return Component(id: id, nodes: nodes, links: links,
                         size: CGSize(width: inset * 2 + CGFloat(lastColumn) * columnStride + nodeSize.width + trailingWidth,
                                      height: inset * 2 + CGFloat(rowCount - 1) * rowStride + nodeSize.height))
    }
}
