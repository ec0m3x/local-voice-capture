import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Detail-Ansicht eines Transkripts: Segmente nach Sprechern, Sprecher-Umbenennung
/// (SPEAKER_00 → eigener Name, Spezifikation §5/§7), Transkript benennen und
/// Speicherort wählen.
struct TranscriptDetailView: View {
    @Bindable var appState: AppState
    let file: TranscriptFile

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                metadataSection
                if !file.transcript.speakerLabels.isEmpty {
                    speakerSection
                }
                segmentsSection
            }
            .padding(16)
        }
        .toolbar {
            Menu {
                ForEach(TranscriptExportFormat.allCases) { format in
                    Button(format.label) { export(format) }
                }
            } label: {
                Label("Exportieren", systemImage: "arrow.up.doc")
            }
            .help("Transkript als Text/Markdown exportieren")

            Button {
                saveAs()
            } label: {
                Label("Benennen / Speichern unter…", systemImage: "square.and.arrow.down")
            }
            .help("Transkript umbenennen oder an einen anderen Ort verschieben")
        }
    }

    // MARK: - Export

    private func export(_ format: TranscriptExportFormat) {
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = file.displayName
        panel.directoryURL = appState.fileStore.exportDirectory(settings: appState.settings)
        panel.prompt = "Exportieren"
        panel.title = "Transkript exportieren"
        if panel.runModal() == .OK, let url = panel.url {
            appState.writeExport(for: file, to: url, format: format)
        }
    }

    // MARK: - Metadaten

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.displayName)
                .font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                GridRow {
                    Text("Aufgenommen:").foregroundStyle(.secondary)
                    Text(file.transcript.recordingDate.formatted(date: .long, time: .standard))
                }
                GridRow {
                    Text("Modell:").foregroundStyle(.secondary)
                    Text(file.transcript.model)
                }
                GridRow {
                    Text("Sprache:").foregroundStyle(.secondary)
                    Text(file.transcript.language)
                }
                if let numSpeakers = file.transcript.numSpeakers {
                    GridRow {
                        Text("Sprecher:").foregroundStyle(.secondary)
                        Text("\(numSpeakers)")
                    }
                }
            }
            .font(.callout)
        }
    }

    // MARK: - Sprecher umbenennen

    private var speakerSection: some View {
        GroupBox("Sprecher") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(file.transcript.speakerLabels, id: \.self) { label in
                    SpeakerRenameRow(appState: appState, file: file, label: label)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    // MARK: - Segmente

    private var segmentsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(file.transcript.segments) { segment in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        if let name = file.transcript.displayName(for: segment.speaker) {
                            Text(name)
                                .font(.caption.bold())
                                .foregroundStyle(.tint)
                        }
                        Text(timeRange(segment))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(segment.text)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func timeRange(_ segment: TranscriptSegment) -> String {
        func format(_ seconds: Double) -> String {
            let total = Int(seconds.rounded())
            return String(format: "%d:%02d", total / 60, total % 60)
        }
        return "\(format(segment.start)) – \(format(segment.end))"
    }

    // MARK: - Benennen / Verschieben

    /// Name + Speicherort des Transkripts wählen (Spezifikation §5) – ein
    /// NSSavePanel deckt beides in einem Schritt ab.
    private func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = file.displayName
        panel.directoryURL = file.url.deletingLastPathComponent()
        panel.prompt = "Speichern"
        panel.title = "Transkript benennen und Speicherort wählen"
        if panel.runModal() == .OK, let destination = panel.url {
            appState.moveTranscript(file, to: destination)
        }
    }
}

/// Eine Zeile "SPEAKER_00 → [eigener Name]" mit Übernahme bei Enter/Fokusverlust.
private struct SpeakerRenameRow: View {
    @Bindable var appState: AppState
    let file: TranscriptFile
    let label: String
    @State private var name: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.callout.monospaced())
                .frame(width: 110, alignment: .leading)
            Image(systemName: "arrow.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Eigener Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .onSubmit { commit() }
        }
        .onAppear {
            name = file.transcript.speakerNames[label] ?? ""
        }
    }

    private func commit() {
        appState.renameSpeaker(in: file, label: label, to: name)
    }
}
