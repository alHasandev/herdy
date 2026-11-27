import AppKit
import SwiftUI

final class HerdyAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            viewModel?.shutdown()
        }
    }
}

@main
struct HerdyDesktopApp: App {
    @NSApplicationDelegateAdaptor(HerdyAppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel()

    var body: some Scene {
        WindowGroup("Herdy", id: "dashboard") {
            MainDashboardView(viewModel: viewModel)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 1060, height: 700)

        MenuBarExtra {
            MenuBarView(viewModel: viewModel)
        } label: {
            Label {
                Text("Herdy")
            } icon: {
                Image(systemName: viewModel.caddyRunning ? "server.rack" : "bolt.horizontal.circle")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
