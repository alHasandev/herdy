import AppKit
import HerdyCore
import SwiftUI

final class HerdyAppDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: AppViewModel?
    weak var dbViewModel: HerdyDBViewModel?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            dbViewModel?.clearRelationshipDiagramCache()
            viewModel?.shutdown()
        }
    }
}

@main
struct HerdyDesktopApp: App {
    @NSApplicationDelegateAdaptor(HerdyAppDelegate.self) private var appDelegate
    @StateObject private var viewModel: AppViewModel
    @StateObject private var dbViewModel: HerdyDBViewModel
    private let codeGraphIndex = CodeGraphIndex()

    init() {
        let appVM = AppViewModel()
        _viewModel = StateObject(wrappedValue: appVM)
        _dbViewModel = StateObject(wrappedValue: HerdyDBViewModel(appViewModel: appVM))
    }

    var body: some Scene {
        WindowGroup("Herdy", id: "dashboard") {
            MainDashboardView(viewModel: viewModel, dbViewModel: dbViewModel)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 1060, height: 700)

        WindowGroup("Site Info", id: "site-info", for: String.self) { $siteID in
            if let site = viewModel.sites.first(where: { $0.id == siteID }) {
                ScrollView {
                    SiteStackView(path: site.path)
                        .id(site.path)
                        .padding(20)
                }
                .navigationTitle("\(site.name) — Info")
                .frame(minWidth: 420, minHeight: 300)
            } else {
                ContentUnavailableView("Site Unavailable", systemImage: "folder.badge.questionmark")
            }
        }
        .defaultSize(width: 670, height: 560)
        .commandsRemoved()

        WindowGroup("Config Site", id: "site-config", for: String.self) { $siteID in
            if let site = viewModel.sites.first(where: { $0.id == siteID }) {
                SiteConfigView(viewModel: viewModel, site: site)
                    .id(site.path)
            } else {
                ContentUnavailableView("Site Unavailable", systemImage: "folder.badge.questionmark")
            }
        }
        .defaultSize(width: 670, height: 680)
        .commandsRemoved()

        WindowGroup("Code Graph", id: "code-graph", for: String.self) { $siteID in
            if let site = viewModel.sites.first(where: { $0.id == siteID }) {
                CodeGraphWindowView(site: site, index: codeGraphIndex)
                    .id(site.path)
                    .navigationTitle("\(site.name) — Code Graph")
                    .frame(minWidth: 900, minHeight: 560)
            } else {
                ContentUnavailableView("Site Unavailable", systemImage: "folder.badge.questionmark")
            }
        }
        .defaultSize(width: 1180, height: 720)
        .commandsRemoved()

        Window("Herdy DB", id: "herdy-db") {
            HerdyDBWindowView(dbViewModel: dbViewModel, appViewModel: viewModel)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear {
                    appDelegate.dbViewModel = dbViewModel
                }
        }
        .defaultSize(width: 1280, height: 820)
        .asPrincipalWindow()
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
                Image(systemName: viewModel.caddyRunning ? "server.rack" : "bolt.horizontal.circle")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private extension Scene {
    func asPrincipalWindow() -> some Scene {
        if #available(macOS 15, *) {
            return windowManagerRole(.principal)
        }
        return self
    }
}
