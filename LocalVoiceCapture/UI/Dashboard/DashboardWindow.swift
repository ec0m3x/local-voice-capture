import AppKit
import SwiftUI

/// Eigenständiges Dashboard-Fenster (Spezifikation §7), geöffnet über den Floating
/// Button oder das Dock-Icon. Zeigt beim allerersten Start stattdessen den Wizard.
@MainActor
final class DashboardWindowController {
    private let window: NSWindow

    init(appState: AppState) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Local Voice Capture"
        window.setFrameAutosaveName("DashboardWindow")
        window.isReleasedWhenClosed = false
        // Wir verwalten die Fenster selbst – keine System-Window-Restoration (vermeidet
        // die harmlose "restoreWindowWithIdentifier … className=(null)"-Konsolenmeldung).
        window.isRestorable = false
        window.center()
        window.contentViewController = NSHostingController(
            rootView: DashboardRootView(appState: appState)
        )
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }
}

/// Wurzel-View: Wizard beim ersten Start, sonst Dashboard.
struct DashboardRootView: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.settings.hasCompletedSetup {
            DashboardView(appState: appState)
        } else {
            SetupWizardView(appState: appState)
        }
    }
}

/// Dashboard mit Sidebar: Warteschlange, Transkripte, Einstellungen.
struct DashboardView: View {
    enum Section: String, CaseIterable, Identifiable {
        case queue = "Warteschlange"
        case transcripts = "Transkripte"
        case settings = "Einstellungen"

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .queue: return "list.bullet.rectangle"
            case .transcripts: return "doc.text"
            case .settings: return "gearshape"
            }
        }
    }

    @Bindable var appState: AppState
    @State private var selection: Section = .queue

    var body: some View {
        // Feste Seitenleiste statt NavigationSplitView: deren automatisches Einklappen
        // (bei flachen/breiten Fenstern) hinterließ Auswahl-Highlight-Artefakte. Diese
        // Aufteilung bleibt stabil; der NavigationStack hält Titel/Toolbar im Detail aktiv.
        HStack(spacing: 0) {
            List(Section.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .frame(width: 200)

            Divider()

            // Bewusst ohne NavigationStack: die hat den Fenstertitel je nach Tab-Inhalt
            // (Form vs. List) unterschiedlich groß gerendert. Ohne sie bleibt der native
            // Fenstertitel über alle Tabs konsistent.
            Group {
                switch selection {
                case .queue:
                    QueueListView(appState: appState)
                case .transcripts:
                    TranscriptsView(appState: appState)
                case .settings:
                    SettingsView(appState: appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}
