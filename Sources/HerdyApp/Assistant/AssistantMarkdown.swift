import SwiftUI
import AppKit

struct AssistantMarkdown: View {
    let source: String

    struct Block {
        var text: AttributedString
        var heading: Int?
        var marker: String?
        var depth = 0
        var quoted = false
        var divider = false
        var code: String?
        var language: String?
        var tableID: Int?
        var rows: [[AttributedString]] = []
    }

    static func parse(_ source: String) -> [Block] {
        guard let document = try? AttributedString(markdown: source), !document.characters.isEmpty else {
            return [Block(text: AttributedString(source))]
        }
        var blocks: [Block] = []
        var seenItems = Set<Int>()
        for (intent, range) in document.runs[\.presentationIntent] {
            var content = AttributedString(document[range])
            content.presentationIntent = nil
            var block = Block(text: content)
            var ordinal: Int?
            var cell: Int?
            var row = 0
            for part in intent?.components ?? [] {
                switch part.kind {
                case .header(let level): block.heading = level
                case .blockQuote: block.quoted = true
                case .thematicBreak: block.divider = true
                case .codeBlock(let language):
                    block.language = language?.split(whereSeparator: \.isWhitespace).first.map(String.init)
                    block.code = String(content.characters)
                case .listItem(let number):
                    if block.depth == 0, seenItems.insert(part.identity).inserted { ordinal = number }
                    block.depth += 1
                case .orderedList:
                    if block.depth == 1, let ordinal { block.marker = "\(ordinal)." }
                case .unorderedList:
                    if block.depth == 1, ordinal != nil { block.marker = "•" }
                case .tableCell(let index): cell = index
                case .tableRow(let index): row = index
                case .table: block.tableID = part.identity
                default: break
                }
            }
            if let cell, let id = block.tableID {
                if blocks.last?.tableID != id { blocks.append(block) }
                let index = blocks.count - 1
                while blocks[index].rows.count <= row { blocks[index].rows.append([]) }
                while blocks[index].rows[row].count <= cell { blocks[index].rows[row].append(AttributedString()) }
                blocks[index].rows[row][cell] = content
            } else {
                blocks.append(block)
            }
        }
        return blocks
    }

    var body: some View {
        let blocks = Self.parse(source)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                let block = blocks[index]
                HStack(alignment: .top, spacing: 6) {
                    if block.quoted { RoundedRectangle(cornerRadius: 2).fill(.secondary).frame(width: 3) }
                    if let marker = block.marker { Text(verbatim: marker) }
                    if let code = block.code {
                        AssistantCodeBlock(code: code, language: block.language)
                    } else if block.divider {
                        Divider()
                    } else if !block.rows.isEmpty {
                        ScrollView(.horizontal) {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                ForEach(block.rows.indices, id: \.self) { row in
                                    GridRow {
                                        ForEach(block.rows[row].indices, id: \.self) { column in
                                            Text(block.rows[row][column])
                                        }
                                    }
                                    .fontWeight(row == 0 ? .semibold : .regular)
                                    if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                                }
                            }.padding(8)
                        }.background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    } else if let level = block.heading {
                        Text(block.text).font(level == 1 ? .title2 : level == 2 ? .title3 : .headline)
                            .fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                    } else {
                        Text(block.text)
                    }
                }
                .padding(.leading, CGFloat(max(0, block.depth - 1)) * 16)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }
}

private struct AssistantCodeBlock: View {
    let code: String
    let language: String?
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: language ?? "Code").foregroundStyle(.secondary)
                Spacer()
                Button {
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(code, forType: .string)
                } label: {
                    Label(copied ? "Copied" : "Copy Code", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .task(id: copied) {
                    guard copied else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    copied = false
                }
            }
            .font(.caption.weight(.medium))
            .padding(10)
            .background(.quaternary)
            ScrollView(.horizontal) {
                Text(CodeHighlight.render(code.hasSuffix("\n") ? String(code.dropLast()) : code, language: language))
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize()
                    .padding(10)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }
}
