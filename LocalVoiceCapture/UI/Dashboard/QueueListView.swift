import SwiftUI

/// Warteschlangen-Ansicht: alle Aufnahmen mit Status, Retry und Löschen
/// (Spezifikation §7). Oben eine Statuszeile zum Dienst.
struct QueueListView: View {
    @Bindable var appState: AppState
    @State private var showClearConfirmation = false

    var body: some View {
        VStack(spacing: 0) {
            serviceStatusBar
            Divider()
            if appState.queue.recordings.isEmpty {
                ContentUnavailableView(
                    "Keine Aufnahmen in der Warteschlange",
                    systemImage: "tray",
                    description: Text("Starte eine Aufnahme über den Floating Button.")
                )
            } else {
                List(appState.queue.recordings.reversed()) { recording in
                    QueueRow(recording: recording, appState: appState)
                }
            }
        }
        .navigationTitle("Warteschlange")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            // WAV-Datei-Auswahl über NSOpenPanel. Funktioniert zuverlässig in
            // sandboxed Apps, weil NSOpenPanel eine Security-Scoped-URL liefert,
            // die direkt gelesen werden darf – kein NSItemProvider-Routing nötig.
            Button {
                appState.openWAVImportPanel()
            } label: {
                Label("WAV importieren", systemImage: "square.and.arrow.down")
            }
            .help("Eine oder mehrere WAV-Dateien auswählen und in die Warteschlange einreihen")

            // Bulk-Retry: setzt alle .failed-Einträge zurück und triggert einen
            // Health-Check, der die Abarbeitung anstößt. Sichtbar nur, wenn es
            // etwas zu retten gibt – sonst leerer Button.
            Button {
                appState.queue.retryAll()
                Task { await appState.health.checkNow() }
            } label: {
                Label("Alle erneut versuchen", systemImage: "arrow.clockwise.circle")
            }
            .help("Alle fehlgeschlagenen Einträge zurücksetzen und die Warteschlange neu starten")
            .disabled(appState.queue.recordings.allSatisfy { $0.status != .failed })

            Button(role: .destructive) {
                showClearConfirmation = true
            } label: {
                Label("Transkribierte entfernen", systemImage: "checkmark.circle.badge.xmark")
            }
            .help("Alle fertig transkribierten Einträge entfernen und deren Audiodateien löschen")
            .disabled(appState.queue.completedCount == 0)
        }
        .confirmationDialog(
            "Fertig transkribierte Aufnahmen entfernen?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("\(appState.queue.completedCount) Eintrag/Einträge + Audiodateien löschen", role: .destructive) {
                appState.queue.removeCompleted(deleteAudioFiles: true)
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Einträge werden aus der Warteschlange entfernt und ihre Audiodateien gelöscht. Die erzeugten Transkripte bleiben erhalten.")
        }
    }

    private var serviceStatusBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
            Text(statusText)
                .font(.callout)
            Spacer()
            if let lastChecked = appState.health.lastChecked {
                Text("Geprüft: \(lastChecked.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Jetzt prüfen") {
                Task { await appState.health.checkNow() }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        switch appState.health.state {
        case .online: return .green
        case .offline: return .orange
        case .unknown: return .gray
        }
    }

    private var statusText: String {
        switch appState.health.state {
        case .online:
            return appState.queue.isProcessing ? "Dienst online – Queue wird abgearbeitet…" : "Transkriptions-Dienst online"
        case .offline:
            return "Dienst offline – \(appState.queue.pendingCount) Aufnahme(n) gepuffert"
        case .unknown:
            return "Dienst-Status unbekannt (Endpoint in den Einstellungen konfigurieren)"
        }
    }
}

private struct QueueRow: View {
    let recording: Recording
    @Bindable var appState: AppState

    var body: some View {
        HStack(spacing: 12) {
            statusIcon
            VStack(alignment: .leading, spacing: 2) {
                Text(recording.fileName)
                HStack(spacing: 8) {
                    Text(recording.sourceLabel)
                    Text(durationText)
                    if let error = recording.lastError {
                        Text(error)
                            .foregroundStyle(.red)
                            .lineLimit(1)
                            .help(error)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            // Retry-Button: sichtbar bei .waiting (Queue pausiert, z. B. Dienst war
            // offline) und .failed (vorheriger Versuch schlug fehl). Bei .transcribing
            // und .done ist der Eintrag nicht retryable – der Button verschwindet dann,
            // damit die Zeile nicht mit deaktivierten Controls überfrachtet wird.
            if recording.status == .waiting || recording.status == .failed {
                Button {
                    appState.queue.retry(recording.id)
                    Task { await appState.health.checkNow() }
                } label: {
                    Label("Erneut versuchen", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(.accentColor)
            }
            Menu {
                Button("Eintrag entfernen") {
                    appState.queue.remove(recording.id, deleteAudioFile: false)
                }
                Button("Eintrag + Audiodatei löschen", role: .destructive) {
                    appState.queue.remove(recording.id, deleteAudioFile: true)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }

    private var durationText: String {
        let seconds = Int(recording.duration.rounded())
        return String(format: "%d:%02d min", seconds / 60, seconds % 60)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch recording.status {
        case .waiting:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
                .help("Wartet auf den Dienst")
        case .transcribing:
            ProgressView()
                .controlSize(.small)
                .help("Wird transkribiert…")
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .help("Fertig")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .help("Fehlgeschlagen")
        }
    }
}
