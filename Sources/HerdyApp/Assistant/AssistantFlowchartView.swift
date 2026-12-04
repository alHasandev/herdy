import A2UICore
import A2UISwiftUI
import AppKit
import BasicCatalogSwiftUI
import HerdyCore
import SwiftUI

@MainActor
struct AssistantFlowchartView: View {
    let diagram: AssistantFlowchart
    let openCanvas: @MainActor @Sendable () -> Void
    let openFullscreen: @MainActor @Sendable () -> Void
    @State private var rendering: Rendering?

    var body: some View {
        Group {
            if let rendering, let surface = rendering.processor.surfaceGroupModel[Self.surfaceID],
               surface.rootNode != nil {
                Surface(viewModel: surface, catalog: rendering.catalog)
                    .a2uiButtonStyle(CompactCanvasButtonStyle())
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: diagram.title).font(.headline)
                    FeatureGraphCanvas(flowchart: diagram, interactive: false).frame(height: 150)
                    HStack(spacing: 6) {
                        Button(action: openCanvas) { Self.openLabel }
                            .accessibilityLabel("Open Canvas")
                        Button(action: openFullscreen) { Self.fullscreenLabel }
                            .help("Open Canvas in Full Screen")
                    }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .task {
            rendering = try? Self.makeRendering(for: diagram, openCanvas: openCanvas, openFullscreen: openFullscreen)
        }
    }

    struct Rendering {
        let processor: MessageProcessor
        let catalog: Catalog<ComponentImplementation>
    }

    private static let surfaceID = "flowchart"
    private static let panelButtonID = "open_canvas"
    private static let fullscreenButtonID = "open_fullscreen"

    private static var openLabel: some View {
        Label("Open", systemImage: "rectangle.righthalf.inset.filled")
            .labelStyle(.titleAndIcon)
            .font(.callout)
    }

    private static var fullscreenLabel: some View {
        Label("Open Canvas in Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
            .labelStyle(.iconOnly)
            .font(.callout)
    }

    static func makeRendering(
        for diagram: AssistantFlowchart,
        openCanvas: @escaping @MainActor @Sendable () -> Void,
        openFullscreen: @escaping @MainActor @Sendable () -> Void
    ) throws -> Rendering {
        let preview = ComponentImplementation(
            api: AnyComponentAPI(name: "FlowchartPreview", schema: try .init(instance: #"{"type":"object"}"#))
        ) { _ in
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: diagram.title).font(.headline)
                FeatureGraphCanvas(flowchart: diagram, interactive: false)
                    .frame(height: 150)
            }
        }
        let buttonLabel = ComponentImplementation(
            api: AnyComponentAPI(name: "OpenCanvasLabel", schema: try .init(instance: #"{"type":"object"}"#))
        ) { _ in
            Self.openLabel
        }
        let fullscreenButtonLabel = ComponentImplementation(
            api: AnyComponentAPI(name: "FullscreenCanvasLabel", schema: try .init(instance: #"{"type":"object"}"#))
        ) { _ in
            Self.fullscreenLabel
        }
        var catalog = BasicCatalogImplementation.makeCatalog(version: .v10)
        catalog.id = "https://herdy.dev/a2ui/catalogs/flowchart/v1"
        catalog.components[preview.name] = preview
        catalog.components[buttonLabel.name] = buttonLabel
        catalog.components[fullscreenButtonLabel.name] = fullscreenButtonLabel
        let processor = MessageProcessor(catalog: catalog)
        let surfaceID = Self.surfaceID
        let panelButtonID = Self.panelButtonID
        let fullscreenButtonID = Self.fullscreenButtonID
        processor.outboundListener = { message in
            guard case .action(let action) = message, action.surfaceID == surfaceID,
                  action.sourceComponentID == action.name else { return }
            switch action.name {
            case panelButtonID: Task { @MainActor in openCanvas() }
            case fullscreenButtonID: Task { @MainActor in openFullscreen() }
            default: break
            }
        }
        let components: [[String: Any]] = [
            ["id": "root", "component": "Card", "child": "content"],
            ["id": "content", "component": "Column", "children": ["preview", "actions"]],
            ["id": "preview", "component": preview.name],
            ["id": "actions", "component": "Row", "children": [panelButtonID, fullscreenButtonID]],
            ["id": panelButtonID, "component": "Button", "child": "button_label",
             "@accessibility": ["label": "Open Canvas"], "action": ["event": ["name": panelButtonID]]],
            ["id": "button_label", "component": buttonLabel.name],
            ["id": fullscreenButtonID, "component": "Button", "child": "fullscreen_label",
             "@accessibility": ["label": "Open Canvas in Full Screen"], "action": ["event": ["name": fullscreenButtonID]]],
            ["id": "fullscreen_label", "component": fullscreenButtonLabel.name]
        ]
        let messages: [[String: Any]] = [
            ["version": "1.0", "createSurface": ["surfaceId": surfaceID, "catalogId": catalog.id]],
            ["version": "1.0", "updateComponents": ["surfaceId": surfaceID, "components": components]]
        ]
        for message in messages {
            try processor.processMessages(.parse(JSONSerialization.data(withJSONObject: message)))
        }
        return Rendering(processor: processor, catalog: catalog)
    }
}

struct AssistantCanvasWindow: View {
    static let sceneID = "assistant-canvas"

    @ObservedObject var assistant: AssistantViewModel
    let turnID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let turnID, let diagram = assistant.flowchart(for: turnID) {
            AssistantCanvasPanel(diagram: diagram, close: { dismiss() })
                .navigationTitle(diagram.title)
                .background(EnterCanvasFullscreen())
        } else {
            ContentUnavailableView("Canvas Unavailable", systemImage: "rectangle.slash")
        }
    }
}

private struct EnterCanvasFullscreen: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowObserver { WindowObserver() }

    func updateNSView(_ nsView: WindowObserver, context: Context) {}

    final class WindowObserver: NSView {
        private weak var requestedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, requestedWindow !== window else { return }
            requestedWindow = window
            DispatchQueue.main.async { [weak self, weak window] in
                guard let window, self?.window === window, !window.styleMask.contains(.fullScreen) else { return }
                window.toggleFullScreen(nil)
            }
        }
    }
}

private struct CompactCanvasButtonStyle: A2UIButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.primary.opacity(configuration.isPressed ? 0.14 : 0.06), in: .rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.13)) }
            .opacity(configuration.isDisabled ? 0.5 : 1)
    }
}

struct AssistantCanvasPanel: View {
    let diagram: AssistantFlowchart
    let close: () -> Void
    @State private var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Canvas").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: diagram.title).font(.headline).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                Button(action: close) {
                    Label("Close Canvas", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Close Canvas")
            }
            .padding(12)
            Divider()
            FeatureGraphCanvas(flowchart: diagram, selection: $selection)
            if let node = diagram.nodes.first(where: { $0.id == selection }) {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: node.label).font(.headline)
                        if let detail = node.detail, !detail.isEmpty {
                            Text(verbatim: detail).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .defaultScrollAnchor(.top)
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 265, idealWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("assistant-canvas-panel")
    }
}
