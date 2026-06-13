import SwiftUI

/// Übersicht aller erstellten Transkripte mit Detail-Ansicht (Spezifikation §7).
struct TranscriptsView: View {
    @Bindable var appState: AppState
    @State private var selectedID: UUID?
    @State private var exportResult: String?

    var body: some View {
        Group {
            if appState.transcriptFiles.isEmpty {
                ContentUnavailableView(
                    "Noch keine Transkripte",
                    systemImage: "doc.text",
                    description: Text("Fertige Transkripte erscheinen hier automatisch.")
                )
            } else {
                // Feste Liste + Divider statt HSplitView: der ziehbare HSplitView-Trenner
                // (verschachtelt im NavigationSplitView-Detail) verursachte verrückende
                // Layout-Artefakte. Diese Aufteilung ist stabil und resize-fest.
                HStack(spacing: 0) {
                    List(appState.transcriptFiles, selection: $selectedID) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.displayName)
                            Text(file.transcript.recordingDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(file.id)
                    }
                    .frame(width: 260)

                    Divider()

                    Group {
                        if let file = appState.transcriptFiles.first(where: { $0.id == selectedID }) {
                            TranscriptDetailView(appState: appState, file: file)
                        } else {
                            ContentUnavailableView(
                                "Kein Transkript ausgewählt",
                                systemImage: "doc.text.magnifyingglass"
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle("Transkripte")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                appState.reloadTranscripts()
            } label: {
                Label("Aktualisieren", systemImage: "arrow.clockwise")
            }
            Menu {
                ForEach(TranscriptExportFormat.allCases) { format in
                    Button("Alle als \(format.label)") {
                        let count = appState.exportAllToDefault(format: format)
                        exportResult = "\(count) Transkript(e) als \(format.label) in den Export-Ordner geschrieben."
                    }
                }
            } label: {
                Label("Alle exportieren", systemImage: "square.and.arrow.up.on.square")
            }
            .help("Alle Transkripte in den Export-Ordner schreiben – Format wählbar")
            .disabled(appState.transcriptFiles.isEmpty)
        }
        .alert("Export", isPresented: .constant(exportResult != nil)) {
            Button("OK") { exportResult = nil }
        } message: {
            Text(exportResult ?? "")
        }
        .onAppear { appState.reloadTranscripts() }
    }
}
