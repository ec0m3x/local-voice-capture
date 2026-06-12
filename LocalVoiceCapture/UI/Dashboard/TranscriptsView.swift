import SwiftUI

/// Übersicht aller erstellten Transkripte mit Detail-Ansicht (Spezifikation §7).
struct TranscriptsView: View {
    @Bindable var appState: AppState
    @State private var selectedID: UUID?

    var body: some View {
        Group {
            if appState.transcriptFiles.isEmpty {
                ContentUnavailableView(
                    "Noch keine Transkripte",
                    systemImage: "doc.text",
                    description: Text("Fertige Transkripte erscheinen hier automatisch.")
                )
            } else {
                HSplitView {
                    List(appState.transcriptFiles, selection: $selectedID) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.displayName)
                            Text(file.transcript.recordingDate.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(file.id)
                    }
                    .frame(minWidth: 220, maxWidth: 320)

                    if let file = appState.transcriptFiles.first(where: { $0.id == selectedID }) {
                        TranscriptDetailView(appState: appState, file: file)
                    } else {
                        ContentUnavailableView(
                            "Kein Transkript ausgewählt",
                            systemImage: "doc.text.magnifyingglass"
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationTitle("Transkripte")
        .toolbar {
            Button {
                appState.reloadTranscripts()
            } label: {
                Label("Aktualisieren", systemImage: "arrow.clockwise")
            }
        }
        .onAppear { appState.reloadTranscripts() }
    }
}
