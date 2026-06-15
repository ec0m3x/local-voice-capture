import Foundation
import Observation

/// Persistente Transkriptions-Warteschlange. Kernregel der Spezifikation:
/// **Die Queue darf nie etwas verlieren.** Jede Statusänderung wird sofort atomar
/// nach queue.json geschrieben; Einträge verschwinden nur durch explizites Löschen
/// durch den Nutzer. Fehlgeschlagene Einträge bleiben mit Fehlertext stehen (Retry).
///
/// @MainActor + @Observable: Die Queue ist gleichzeitig das UI-Modell der
/// Warteschlangen-Ansicht. Die eigentliche Netzwerk-Arbeit läuft in async-Tasks.
@MainActor
@Observable
final class TranscriptionQueue {
    private(set) var recordings: [Recording] = []
    private(set) var isProcessing = false

    @ObservationIgnored private let fileStore: FileStore
    @ObservationIgnored private let apiClient: TranscriptionAPIClient
    /// Settings werden pro Verarbeitungsschritt frisch geholt, damit Änderungen
    /// (Endpoint, Modell, Speicherort) sofort greifen.
    @ObservationIgnored private let settingsProvider: @MainActor () -> AppSettings
    /// Hook für die System-Benachrichtigung nach jeder fertigen Transkription.
    @ObservationIgnored var onTranscriptCompleted: (@MainActor (Recording, Transcript) -> Void)?

    // Duplikat-Indizes – werden beim Restore aus den Aufnahmen befüllt und beim
    // Entfernen aktualisiert. Werden nicht persistiert, sondern aus `recordings`
    // rekonstruiert – single source of truth.
    @ObservationIgnored private var knownContentHashes: Set<String> = []
    @ObservationIgnored private var knownSourcePaths: Set<String> = []

    init(
        fileStore: FileStore = .shared,
        apiClient: TranscriptionAPIClient = TranscriptionAPIClient(),
        settingsProvider: @escaping @MainActor () -> AppSettings
    ) {
        self.fileStore = fileStore
        self.apiClient = apiClient
        self.settingsProvider = settingsProvider

        // Queue aus queue.json wiederherstellen. Einträge, die beim letzten Beenden
        // mitten in der Transkription waren, zurück auf "wartend" setzen.
        var restored = fileStore.readQueue()
        for index in restored.indices where restored[index].status == .transcribing {
            restored[index].status = .waiting
        }
        recordings = restored
        rebuildDuplicateIndexes()
        persist()
    }

    /// True, wenn bereits ein Eintrag mit identischem SHA-256 existiert.
    func hasContentHash(_ hash: String) -> Bool {
        knownContentHashes.contains(hash)
    }

    /// True, wenn bereits ein Eintrag vom selben Original-Pfad existiert (schneller
    /// Vor-Check, bevor wir die teure Hash-Berechnung anstoßen).
    func hasImportedSourcePath(_ path: String) -> Bool {
        knownSourcePaths.contains(path)
    }

    /// Nach jeder Mutation an `recordings` aufrufen (außer remove, dort werden die
    /// Index-Einträge direkt mit entfernt).
    private func rebuildDuplicateIndexes() {
        knownContentHashes = Set(recordings.compactMap { $0.contentHash })
        knownSourcePaths = Set(recordings.compactMap { $0.originalSourcePath })
    }

    // MARK: - Mutationen

    func enqueue(_ recording: Recording) {
        recordings.append(recording)
        if let hash = recording.contentHash { knownContentHashes.insert(hash) }
        if let path = recording.originalSourcePath { knownSourcePaths.insert(path) }
        persist()
    }

    func retry(_ id: UUID) {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[index].status = .waiting
        recordings[index].lastError = nil
        persist()
    }

    /// Setzt alle `.failed` und `.waiting` (außer denen, die gerade transkribiert
    /// werden) auf `.waiting` zurück, damit `processQueue` sie erneut abarbeitet.
    /// Idempotent: `lastError` wird geleert, doppeltes Aufrufen ist ein No-Op.
    /// Liefert die Anzahl tatsächlich zurückgesetzter Einträge.
    @discardableResult
    func retryAll() -> Int {
        var changed = 0
        for index in recordings.indices where recordings[index].status == .failed {
            recordings[index].status = .waiting
            recordings[index].lastError = nil
            changed += 1
        }
        if changed > 0 { persist() }
        return changed
    }

    /// Entfernt den Queue-Eintrag; optional auch die Audiodatei auf der Platte.
    func remove(_ id: UUID, deleteAudioFile: Bool) {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        let recording = recordings[index]
        if deleteAudioFile {
            try? FileManager.default.removeItem(at: recording.fileURL)
            if let systemURL = recording.systemFileURL {
                try? FileManager.default.removeItem(at: systemURL)
            }
        }
        recordings.remove(at: index)
        // Duplikat-Indizes neu aufbauen, falls noch andere Einträge denselben
        // Hash/Pfad hatten (selten, aber korrekt).
        rebuildDuplicateIndexes()
        persist()
    }

    var pendingCount: Int {
        recordings.filter { $0.status == .waiting || $0.status == .failed }.count
    }

    var completedCount: Int {
        recordings.filter { $0.status == .done }.count
    }

    /// Entfernt alle fertig transkribierten Einträge aus der Queue und löscht deren
    /// Audiodateien (Mikrofon- und ggf. Systemaudio-Spur). Die erzeugten Transkripte
    /// bleiben erhalten – nur die nicht mehr benötigten Audiodateien werden gelöscht.
    func removeCompleted(deleteAudioFiles: Bool = true) {
        let completed = recordings.filter { $0.status == .done }
        guard !completed.isEmpty else { return }
        if deleteAudioFiles {
            for recording in completed {
                try? FileManager.default.removeItem(at: recording.fileURL)
                if let systemURL = recording.systemFileURL {
                    try? FileManager.default.removeItem(at: systemURL)
                }
            }
        }
        recordings.removeAll { $0.status == .done }
        rebuildDuplicateIndexes()
        persist()
    }

    private func persist() {
        // Fehler beim Schreiben werden bewusst nicht eskaliert – die In-Memory-Queue
        // bleibt korrekt, der nächste erfolgreiche persist() heilt die Datei.
        try? fileStore.writeQueue(recordings)
    }

    // MARK: - Abarbeitung

    /// Arbeitet alle wartenden Einträge sequenziell ab. Wird vom HealthChecker
    /// aufgerufen, sobald der Dienst erreichbar ist. Bricht ab, wenn der Dienst
    /// während der Abarbeitung wegbricht (Einträge bleiben "wartend").
    func processQueue() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        while let next = recordings.first(where: { $0.status == .waiting }) {
            let settings = settingsProvider()
            guard !settings.endpointURL.isEmpty else { return }

            update(next.id) { $0.status = .transcribing; $0.lastError = nil }

            do {
                let result = try await transcribe(recording: next, settings: settings)
                try finishTranscription(recordingID: next.id, result: result, settings: settings)
            } catch let error as TranscriptionAPIClient.APIError {
                if case .unreachable(let message) = error {
                    // Dienst weg → Eintrag zurück auf "wartend", Abarbeitung stoppen.
                    update(next.id) { $0.status = .waiting; $0.lastError = message }
                    return
                }
                update(next.id) { $0.status = .failed; $0.lastError = error.localizedDescription }
            } catch {
                update(next.id) { $0.status = .failed; $0.lastError = error.localizedDescription }
            }
        }
    }

    /// Transkribiert einen Queue-Eintrag. Einzelaufnahme = ein Upload. Meeting-Aufnahme
    /// = zwei Uploads: Mic-Spur (alle Segmente bekommen deinen Namen) + Systemaudio-Spur
    /// (diarisiert), anschließend per Zeitstempel zu einem Ergebnis zusammengeführt.
    private func transcribe(recording: Recording, settings: AppSettings) async throws -> TranscriptionResult {
        if recording.isMeeting, let systemURL = recording.systemFileURL {
            // Mic-Spur: diarisieren (für die Segment-Zeitstempel), dann alle Segmente auf
            // deinen Namen umlabeln – am Mikrofon bist nur du.
            let micRaw = try await apiClient.transcribe(
                fileURL: recording.fileURL,
                endpoint: settings.endpointURL,
                apiKey: settings.apiKey,
                profile: .diarization,
                model: settings.model,
                language: settings.language.rawValue
            )
            let userName = settings.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            let micSegments = TranscriptMerger.relabel(
                micRaw.segments,
                speaker: userName.isEmpty ? "Ich" : userName
            )

            // Systemaudio-Spur: diarisieren (nur die Remote-Teilnehmer).
            let systemResult = try await apiClient.transcribe(
                fileURL: systemURL,
                endpoint: settings.endpointURL,
                apiKey: settings.apiKey,
                profile: .diarization,
                model: settings.model,
                language: settings.language.rawValue
            )

            return TranscriptMerger.merge(
                userSegments: micSegments,
                systemSegments: systemResult.segments,
                language: micRaw.language ?? systemResult.language
            )
        }

        return try await apiClient.transcribe(
            fileURL: recording.fileURL,
            endpoint: settings.endpointURL,
            apiKey: settings.apiKey,
            profile: settings.backendProfile,
            model: settings.model,
            language: settings.language.rawValue
        )
    }

    private func finishTranscription(
        recordingID: UUID,
        result: TranscriptionResult,
        settings: AppSettings
    ) throws {
        guard let recording = recordings.first(where: { $0.id == recordingID }) else { return }

        let transcript = Transcript(
            id: UUID(),
            transcript: Transcript.flattenedText(segments: result.segments, speakerNames: [:]),
            segments: result.segments,
            speakerNames: [:],
            numSpeakers: result.numSpeakers,
            recordingDate: recording.recordedAt,
            model: settings.model,
            language: result.language ?? settings.language.rawValue
        )

        // Default-Name = Audio-Basisname; der Nutzer kann das Transkript danach
        // im Dashboard umbenennen und einen anderen Speicherort wählen.
        let defaultName = (recording.fileName as NSString).deletingPathExtension
        let directory = fileStore.transcriptDirectory(settings: settings)
        let url = try fileStore.writeTranscript(transcript, name: defaultName, to: directory)

        // Auto-Export (Text/Markdown) in den Standard-Export-Ordner, falls aktiviert.
        if settings.autoExportEnabled {
            let content = TranscriptExporter.export(transcript, title: defaultName, format: settings.exportFormat)
            try? fileStore.writeExport(
                content,
                name: defaultName,
                fileExtension: settings.exportFormat.fileExtension,
                to: fileStore.exportDirectory(settings: settings)
            )
        }

        update(recordingID) {
            $0.status = .done
            $0.transcriptPath = url.path
            $0.transcriptID = transcript.id
        }
        onTranscriptCompleted?(recording, transcript)
    }

    private func update(_ id: UUID, _ mutate: (inout Recording) -> Void) {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        mutate(&recordings[index])
        persist()
    }
}
