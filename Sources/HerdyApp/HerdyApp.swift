import AppKit
import HerdyCore
import SwiftUI

final class HerdyAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?
    weak var dbViewModel: HerdyDBViewModel?
    private var showDashboard: (() -> Void)?

    private var didLaunch = false

    // Scene registration can precede the first window and repeat on activation.
    func connectDashboard(show: @escaping () -> Void, startServices: () -> Void) {
        showDashboard = show
        guard !didLaunch else { return }
        didLaunch = true
        show()
        startServices()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleURL.pathExtension != "app",
           let icon = HerdyBrandAssets.appIconImage {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let showDashboard else { return true }
        showDashboard()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            dbViewModel?.shutdown()
            viewModel?.shutdown()
        }
    }
}

@main
struct HerdyDesktopApp: App {
    @NSApplicationDelegateAdaptor(HerdyAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @StateObject private var viewModel: AppViewModel
    @StateObject private var dbViewModel: HerdyDBViewModel
    private let codeGraphIndex = CodeGraphIndex()

    init() {
        let appVM = AppViewModel()
        _viewModel = StateObject(wrappedValue: appVM)
        _dbViewModel = StateObject(wrappedValue: HerdyDBViewModel(appViewModel: appVM))
    }

    var body: some Scene {
        Window("Herdy", id: "dashboard") {
            MainDashboardView(viewModel: viewModel, dbViewModel: dbViewModel)
                .frame(minWidth: 920, minHeight: 600)
        }
        .defaultSize(width: 1060, height: 700)
        .dashboardLaunchBehavior()
        .onChange(of: scenePhase, initial: true) {
            appDelegate.viewModel = viewModel
            appDelegate.dbViewModel = dbViewModel
            appDelegate.connectDashboard {
                [openWindow] in openWindow(id: "dashboard")
            } startServices: {
                Task { @MainActor [viewModel] in
                    viewModel.startConfiguredSitesOnLaunch()
                }
            }
        }

        WindowGroup("Project Explorer", id: "code-graph", for: String.self) { $siteID in
            if let site = viewModel.sites.first(where: { $0.id == siteID }) {
                ProjectExplorerWindowView(site: site, index: codeGraphIndex, assistant: viewModel.assistant, paths: viewModel.herdyPaths)
                    .id(site.path)
                    .navigationTitle("\(site.name) — Project Explorer")
                    .frame(minWidth: 900, minHeight: 560)
            } else {
                ContentUnavailableView("Site Unavailable", systemImage: "folder.badge.questionmark")
            }
        }
        .defaultSize(width: 1180, height: 720)
        .commandsRemoved()

        WindowGroup("Canvas", id: AssistantCanvasWindow.sceneID, for: UUID.self) { $turnID in
            AssistantCanvasWindow(assistant: viewModel.assistant, turnID: turnID)
                .frame(minWidth: 480, minHeight: 320)
        }
        .defaultSize(width: 1080, height: 720)
        .commandsRemoved()

        Window("Herdy DB", id: "herdy-db") {
            HerdyDBWindowView(dbViewModel: dbViewModel, appViewModel: viewModel)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandMenu("Database") {
                Button("New SQL Query") {
                    dbViewModel.openNewQuery()
                }
                .keyboardShortcut("y", modifiers: .command)

                Button("Open Console") {
                    dbViewModel.openConsole()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Refresh Active") {
                    dbViewModel.refreshActive()
                }
                .keyboardShortcut("r", modifiers: .command)

                Divider()

                Button("Toggle Navigation Pane") {
                    dbViewModel.showNavigationPane.toggle()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Toggle Information Pane") {
                    dbViewModel.showInspectorPane.toggle()
                }
                .keyboardShortcut("2", modifiers: .command)

                Divider()

                Button("Previous Tab") {
                    dbViewModel.selectPreviousTab()
                }
                .keyboardShortcut("{", modifiers: .command)

                Button("Next Tab") {
                    dbViewModel.selectNextTab()
                }
                .keyboardShortcut("}", modifiers: .command)

                Button("Close Active Tab") {
                    dbViewModel.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: [.command, .option])
            }
        }

        MenuBarExtra {
            MenuBarView(viewModel: viewModel, dbViewModel: dbViewModel)
        } label: {
            Label {
                Text("Herdy")
            } icon: {
                HerdyMenuBarIconView(isActive: viewModel.caddyRunning)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private extension Scene {
    func dashboardLaunchBehavior() -> some Scene {
        if #available(macOS 15, *) {
            return windowManagerRole(.principal).defaultLaunchBehavior(.presented)
        }
        return self
    }
}
