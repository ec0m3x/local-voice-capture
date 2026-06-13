import SwiftUI

/// Inhalt des Floating Panels: kompakt, dezent, wenig Platz (Spezifikation §1).
/// Links Aufnahme-/Live-Button, daneben Modus-Umschalter, Status-Punkt und
/// Dashboard-Zugriff.
struct FloatingButtonView: View {
    @Bindable var appState: AppState
    let openDashboard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            primaryButton
            modePicker
            if appState.captureMode == .record {
                sourcePicker
            }
            statusDot
            dashboardButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.quaternary))
    }

    // MARK: - Hauptbutton (Start/Stop)

    private var isActive: Bool {
        appState.captureMode == .record ? appState.isRecording : appState.liveTranscriber.isActive
    }

    private var primaryButton: some View {
        Button {
            switch appState.captureMode {
            case .record: appState.toggleRecording()
            case .live: appState.toggleLive()
            }
        } label: {
            Image(systemName: isActive ? "stop.circle.fill" : "record.circle")
                .font(.system(size: 24))
                .foregroundStyle(isActive ? .red : .primary)
                .symbolRenderingMode(.hierarchical)
        }
        .buttonStyle(.plain)
        .help(isActive ? "Stoppen" : (appState.captureMode == .record ? "Aufnahme starten" : "Live-Transkription starten"))
    }

    // MARK: - Modus

    private var modePicker: some View {
        Menu {
            ForEach(CaptureMode.allCases) { mode in
                Button {
                    appState.captureMode = mode
                } label: {
                    if appState.captureMode == mode {
                        Label(mode.label, systemImage: "checkmark")
                    } else {
                        Text(mode.label)
                    }
                }
            }
        } label: {
            Image(systemName: appState.captureMode == .record ? "waveform" : "text.bubble")
                .font(.system(size: 14))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Modus: \(appState.captureMode.label)")
    }

    // MARK: - Audioquelle

    /// Schnellauswahl der Audioquelle direkt im Panel (zusätzlich zu den Einstellungen).
    /// Während einer laufenden Aufnahme deaktiviert – die Quelle darf nicht mitten im
    /// Mitschnitt wechseln.
    private var sourcePicker: some View {
        Menu {
            ForEach(AudioSource.allCases) { source in
                Button {
                    appState.settings.audioSource = source
                } label: {
                    if appState.settings.audioSource == source {
                        Label(source.label, systemImage: "checkmark")
                    } else {
                        Text(source.label)
                    }
                }
            }
        } label: {
            Image(systemName: appState.settings.audioSource.systemImage)
                .font(.system(size: 14))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(appState.isRecording)
        .help("Audioquelle: \(appState.settings.audioSource.label)")
    }

    // MARK: - Status

    /// Status-Anzeige: rot pulsierend = Aufnahme, grün = Dienst erreichbar,
    /// orange = Dienst offline, grau = unbekannt/kein Endpoint.
    private var statusDot: some View {
        Circle()
            .fill(statusColor)
            .frame(width: 8, height: 8)
            .help(statusHelp)
    }

    private var statusColor: Color {
        if isActive { return .red }
        switch appState.health.state {
        case .online: return .green
        case .offline: return .orange
        case .unknown: return .gray
        }
    }

    private var statusHelp: String {
        if isActive { return appState.captureMode == .record ? "Aufnahme läuft" : "Live-Transkription läuft" }
        switch appState.health.state {
        case .online: return "Transkriptions-Dienst erreichbar"
        case .offline: return "Transkriptions-Dienst offline – Aufnahmen werden gepuffert"
        case .unknown: return "Dienst-Status unbekannt"
        }
    }

    // MARK: - Dashboard

    private var dashboardButton: some View {
        Button(action: openDashboard) {
            Image(systemName: "rectangle.grid.2x2")
                .font(.system(size: 13))
        }
        .buttonStyle(.plain)
        .help("Dashboard öffnen")
    }
}
