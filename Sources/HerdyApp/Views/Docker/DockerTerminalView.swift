import AppKit
import HerdyCore
import SwiftTerm
import SwiftUI

final class HerdyContainerTerminalView: LocalProcessTerminalView {
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option),
           event.clickCount == 1,
           handleOptionClickCursorReposition(with: event) {
            window?.makeFirstResponder(self)
            return
        }
        super.mouseDown(with: event)
        window?.makeFirstResponder(self)
    }

    private func handleOptionClickCursorReposition(with event: NSEvent) -> Bool {
        let inputState = terminalInputStateSnapshot()
        if let inputState, allowMouseReporting && inputState.mouseMode != .off {
            // Let mouse-aware TUI apps (vim/htop/tmux) handle pointer events themselves.
            return false
        }

        let state = terminalStateSnapshot()
        let cols = max(1, state.dimensions.cols)
        let rows = max(1, state.dimensions.rows)
        let point = convert(event.locationInWindow, from: nil)
        guard point.x.isFinite, point.y.isFinite, bounds.width > 0, bounds.height > 0 else {
            return false
        }

        let caret = caretFrame
        let cellWidth: CGFloat
        if state.cursor.col > 0, caret.minX > 0 {
            cellWidth = caret.minX / CGFloat(state.cursor.col)
        } else if caret.width > 3 {
            cellWidth = caret.width
        } else {
            cellWidth = bounds.width / CGFloat(cols)
        }
        let cellHeight = caret.height > 4 ? caret.height : (bounds.height / CGFloat(rows))

        guard cellWidth > 0, cellHeight > 0 else { return false }

        // Only reposition horizontally when clicking on (or within 1 row of) the current cursor line.
        if !caret.isEmpty && abs(point.y - caret.midY) > cellHeight * 1.5 {
            return false
        }

        let targetCol = max(0, min(cols - 1, Int(floor(point.x / cellWidth))))
        let delta = targetCol - state.cursor.col
        guard delta != 0 else { return true }

        let useAppCursor = inputState?.applicationCursor ?? false
        let leftSeq = useAppCursor ? "\u{1B}OD" : "\u{1B}[D"
        let rightSeq = useAppCursor ? "\u{1B}OC" : "\u{1B}[C"
        let sequence = String(repeating: delta < 0 ? leftSeq : rightSeq, count: min(abs(delta), cols))
        send(data: Array(sequence.utf8)[...])
        return true
    }
}

struct DockerTerminalRepresentable: NSViewRepresentable {
    let containerID: String
    let execSpec: DockerExecProcessSpec
    let sessionNonce: UUID
    @Binding var statusText: String
    @Binding var isConnected: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(statusText: $statusText, isConnected: $isConnected)
    }

    func makeNSView(context: Context) -> HerdyContainerTerminalView {
        let view = HerdyContainerTerminalView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        view.processDelegate = context.coordinator
        view.optionAsMetaKey = false
        view.allowMouseReporting = true
        view.configureNativeColors()
        view.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        context.coordinator.terminalView = view
        context.coordinator.startSession(containerID: containerID, spec: execSpec, nonce: sessionNonce)
        DispatchQueue.main.async {
            view.window?.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ nsView: HerdyContainerTerminalView, context: Context) {
        if context.coordinator.activeNonce != sessionNonce || context.coordinator.activeContainerID != containerID {
            context.coordinator.startSession(containerID: containerID, spec: execSpec, nonce: sessionNonce)
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    static func dismantleNSView(_ nsView: HerdyContainerTerminalView, coordinator: Coordinator) {
        coordinator.stopSession(updateBinding: false)
    }

    @MainActor
    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        weak var terminalView: HerdyContainerTerminalView?
        var activeContainerID: String?
        var activeNonce: UUID?
        private var hasRunningProcess = false
        private var statusText: Binding<String>
        private var isConnected: Binding<Bool>

        init(statusText: Binding<String>, isConnected: Binding<Bool>) {
            self.statusText = statusText
            self.isConnected = isConnected
        }

        func startSession(containerID: String, spec: DockerExecProcessSpec, nonce: UUID) {
            stopSession(updateBinding: false)
            activeContainerID = containerID
            activeNonce = nonce
            hasRunningProcess = true
            isConnected.wrappedValue = true
            statusText.wrappedValue = "Connected"

            terminalView?.startProcess(
                executable: spec.executable,
                args: spec.arguments,
                environment: spec.environment,
                execName: "docker"
            )
        }

        func stopSession(updateBinding: Bool = true) {
            if hasRunningProcess {
                terminalView?.terminate()
                hasRunningProcess = false
            }
            if updateBinding {
                isConnected.wrappedValue = false
            }
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            hasRunningProcess = false
            isConnected.wrappedValue = false
            if let exitCode {
                statusText.wrappedValue = "Exited (\(exitCode))"
            } else {
                statusText.wrappedValue = "Disconnected"
            }
        }

        func processFailedToStart(source: TerminalView, error: LocalProcessError) {
            hasRunningProcess = false
            isConnected.wrappedValue = false
            statusText.wrappedValue = "Failed: \(error.localizedDescription)"
        }
    }
}

struct DockerTerminalTabView: View {
    @ObservedObject var docker: DockerViewModel
    let container: DockerContainer

    @State private var sessionNonce = UUID()
    @State private var statusText = "Connecting..."
    @State private var isConnected = false
    @State private var specError: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(isConnected ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Text("Tip: Arrow keys & Option+Click cursor positioning supported")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                Spacer()

                Button {
                    sessionNonce = UUID()
                    specError = nil
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(!container.state.isRunning)

                Button {
                    docker.openContainerShellInTerminalApp(container)
                } label: {
                    Label("Open in Terminal.app", systemImage: "terminal")
                }
                .controlSize(.small)
                .disabled(!container.state.isRunning)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if !container.state.isRunning {
                ContentUnavailableView {
                    Label("Container Is Stopped", systemImage: "terminal")
                } description: {
                    Text("Start the container first to open an interactive shell session.")
                } actions: {
                    Button("Start Container") {
                        docker.startContainer(container)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let spec = try? docker.execProcessSpec(for: container) {
                DockerTerminalRepresentable(
                    containerID: container.id,
                    execSpec: spec,
                    sessionNonce: sessionNonce,
                    statusText: $statusText,
                    isConnected: $isConnected
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Docker CLI Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(specError ?? "Could not locate the `docker` binary.")
                )
            }
        }
    }
}
