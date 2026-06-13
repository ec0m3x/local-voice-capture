import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Übersicht aller erstellten Transkripte mit Detail-Ansicht (Spezifikation §7).
/// Das zuletzt erstellte Transkript ist standardmäßig ausgewählt. Aktionen (Export,
/// Löschen) beziehen sich auf das ausgewählte Transkript und erscheinen nur dann.
struct TranscriptsView: View {
    @Bindable var appState: AppState
    @State private var selectedID: UUID?
    @State private var showDeleteConfirmation = false

    /// Aktuell ausgewähltes Transkript (falls vorhanden).
    private var selectedFile: TranscriptFile? {
        appState.transcriptFiles.first { $0.id == selectedID }
    }

    var body: some View {
        Group {
            if appState.transcriptFiles.isEmpty {
                ContentUnavailableView(
                    "Noch keine Transkripte",
                    systemImage: "doc.text",
                    description: Text("Fertige Transkripte erscheinen hier automatisch.")
                )
            } else {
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
                        if let file = selectedFile {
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

            // Aktionen nur, wenn ein Transkript ausgewählt ist.
            if let file = selectedFile {
                Button {
                    export(file)
                } label: {
                    Label("Exportieren", systemImage: "square.and.arrow.up")
                }
                .help("Transkript exportieren – Format (Text/Markdown) im Speicherdialog wählbar")

                Button(role: .destructive) {
                    showDeleteConfirmation = true
                } label: {
                    Label("Löschen", systemImage: "trash")
                }
                .help("Dieses Transkript löschen")
            }
        }
        .confirmationDialog(
            "Transkript löschen?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Löschen", role: .destructive) {
                if let file = selectedFile { appState.deleteTranscript(file) }
            }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Die Transkript-Datei „\(selectedFile?.displayName ?? "")“ wird gelöscht. Die zugehörige Audiodatei bleibt unberührt.")
        }
        .onAppear {
            appState.reloadTranscripts()
            selectMostRecentIfNeeded()
        }
        .onChange(of: appState.transcriptFiles.map(\.id)) { _, _ in
            selectMostRecentIfNeeded()
        }
    }

    /// Wählt das neueste Transkript, wenn (noch) keine gültige Auswahl besteht
    /// (`transcriptFiles` ist nach Datum absteigend sortiert → erstes = neuestes).
    private func selectMostRecentIfNeeded() {
        if selectedID == nil || !appState.transcriptFiles.contains(where: { $0.id == selectedID }) {
            selectedID = appState.transcriptFiles.first?.id
        }
    }

    // MARK: - Export

    /// Speicherdialog mit Format-Auswahl: bei mehreren erlaubten Typen zeigt macOS
    /// automatisch ein „Dateiformat"-Dropdown (Text .txt / Markdown .md).
    private func export(_ file: TranscriptFile) {
        let panel = NSSavePanel()
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        panel.allowedContentTypes = [.plainText, markdownType]
        panel.nameFieldStringValue = file.displayName
        panel.directoryURL = appState.fileStore.exportDirectory(settings: appState.settings)
        panel.prompt = "Exportieren"
        panel.title = "Transkript exportieren"
        if panel.runModal() == .OK, let url = panel.url {
            let format: TranscriptExportFormat = url.pathExtension.lowercased() == "md" ? .markdown : .text
            appState.writeExport(for: file, to: url, format: format)
        }
    }
}
