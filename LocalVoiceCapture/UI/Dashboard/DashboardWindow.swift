import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
    /// Wahr, solange ein gültiger Drag über dem Fenster schwebt. Steuert das Drop-Highlight.
    @State private var isTargetedForDrop = false

    var body: some View {
        // Drop-Target muss AUẞERHALB der inneren HStack liegen. Hintergrund: die
        // `List` in der Sidebar und der `Group`-Switch im Detail-Bereich sind
        // NSScrollView-Bridges, die Drag-Events teilweise für die eigene Selection
        // konsumieren. Mit dem Drop auf einem äußeren `ZStack`, der die HStack nur
        // als Inhalt trägt, landen WAV-Drops verlässlich in `handleDrop` – egal auf
        // welchem Tab und an welcher Stelle im Fenster.
        ZStack {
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
        // Drop-Target für WAV-Dateien. Wichtig: macOS prüft die hier deklarierten
        // UTTypes, BEVOR das Drop-Overlay überhaupt angezeigt wird. Finder liefert
        // .wav-Dateien unter `com.microsoft.waveform-audio` (UTType.wav), manche
        // Quellen (Browser-Downloads, Audio-Apps) unter `public.file-url`. Wir
        // deklarieren beide, damit das Overlay in allen Fällen erscheint; die
        // eigentliche WAV-Filterung passiert in `handleDrop` per Dateiendung.
        .onDrop(of: [.wav, .fileURL], isTargeted: $isTargetedForDrop) { providers in
            handleDrop(providers: providers)
        }
        .overlay(alignment: .center) {
            if isTargetedForDrop {
                DropOverlay()
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isTargetedForDrop)
    }

    /// Sammelt Datei-URLs aus den Drop-Providern und reicht sie an `AppState` weiter.
    /// Gibt `true` zurück, sobald mindestens ein Provider überhaupt eine passende
    /// Repräsentation anbietet – `true` lässt SwiftUI den Drop visuell als erfolgreich
    /// abschließen. Das eigentliche Auswerten der URLs passiert asynchron in der
    /// `loadInPlaceFileRepresentation`-Completion.
    ///
    /// Strategie: pro Provider genau **ein** `loadInPlaceFileRepresentation`-Versuch
    /// mit dem am besten passenden angebotenen Type-Identifier. In sandboxed Apps
    /// liefert nur genau eine Repräsentation pro Identifier verwertbare Daten – mehr
    /// Versuche pro Provider machen keinen Sinn, der erste Treffer gewinnt.
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let preferredTypes: [(UTType, String)] = [
            (UTType.wav, "wav"),
            (UTType.audio, "audio"),
            (UTType.fileURL, "file-url"),
            (UTType.data, "data"),
            (UTType.item, "item")
        ]

        var collected = false
        for provider in providers {
            let offered = provider.registeredTypeIdentifiers
            guard !offered.isEmpty else { continue }
            // Besten verfügbaren Type-Identifier wählen.
            let chosen = preferredTypes.first(where: { offered.contains($0.0.identifier) })
            guard let (type, label) = chosen else { continue }
            collected = true
            // loadInPlaceFileRepresentation: bevorzugt für sandboxübergreifende Drops.
            // Liefert eine `URL?` Completion; macOS entscheidet selbst, ob die Datei
            // als In-Place-File geöffnet werden darf.
            provider.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { [appState] url, _, error in
                Task { @MainActor in
                    if let url, url.isFileURL {
                        appState.importWAVs([url])
                        print("[Drop] ✓ \(url.lastPathComponent) (via \(label))")
                    } else {
                        let msg = "loadInPlaceFileRepresentation für \(label) lieferte keine lesbare URL (error: \(error?.localizedDescription ?? "?"))"
                        appState.lastErrorMessage = msg
                        print("[Drop]", msg)
                    }
                }
            }
        }
        return collected
    }
}

/// Visuelles Highlight während eines gültigen WAV-Drags. Zeigt einen Hinweis-Text, der
/// dem Nutzer klar macht, was passieren wird.
private struct DropOverlay: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.accentColor.opacity(0.08))
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            VStack(spacing: 8) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 40, weight: .light))
                Text("WAV-Datei ablegen, um sie zur Transkription einzureihen")
                    .font(.callout)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(Color.accentColor)
            .padding()
        }
        .padding(24)
    }
}
