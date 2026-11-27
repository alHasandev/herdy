import AppKit
import SwiftUI

struct SourceUpdateView: View {
    @ObservedObject var updater: SourceUpdater
    var onInstall: () -> Void = {}

    var body: some View {
        GroupBox("Herdy Updates") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Installed: \(updater.installedBuildLabel)")
                    .font(.callout.weight(.medium))

                Text(updater.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button("Check for Updates") { updater.check() }
                        .disabled(!updater.canCheck)
                    Button("Install Update") {
                        updater.install()
                        onInstall()
                    }
                    .disabled(!updater.canInstall)

                    if FileManager.default.fileExists(atPath: updater.logURL.path) {
                        Button("Open Update Log") { NSWorkspace.shared.open(updater.logURL) }
                    }

                    if case .checking = updater.status {
                        ProgressView().controlSize(.small)
                    } else if case .installing = updater.status {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
