import AppKit
import SwiftUI

/// App-Einstieg. Die Fenster (Floating Panel, Dashboard, Live-Popup) werden bewusst
/// über AppKit (NSPanel/NSWindow) verwaltet statt über SwiftUI-Scenes: Das Floating
/// Panel braucht NSPanel-Verhalten (.floating, nonactivating), und das Dashboard
/// muss aus dem Panel heraus geöffnet werden können – außerhalb der SwiftUI-
/// Scene-Hierarchie ist `openWindow` nicht verfügbar.
@main
struct LocalVoiceCaptureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Leere Settings-Scene: SwiftUI verlangt mindestens eine Scene;
        // die echten Fenster verwaltet der AppDelegate.
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var appState: AppState!
    private var floatingPanelController: FloatingPanelController!
    private var dashboardController: DashboardWindowController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appState = AppState()
        self.appState = appState

        dashboardController = DashboardWindowController(appState: appState)
        floatingPanelController = FloatingPanelController(
            appState: appState,
            openDashboard: { [weak self] in self?.showDashboard() }
        )

        floatingPanelController.show()
        appState.startServices()

        // Erster Start: Dashboard mit Setup-Wizard öffnen.
        if !appState.settings.hasCompletedSetup {
            showDashboard()
        }
    }

    func showDashboard() {
        dashboardController.show()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Klick aufs Dock-Icon öffnet das Dashboard wieder.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // App lebt im Floating Button weiter.
    }
}
