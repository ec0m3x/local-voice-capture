import Foundation

/// Ein Queue-Eintrag: eine lokal gespeicherte Aufnahme samt Transkriptions-Status.
/// Wird als Teil von `queue.json` persistiert und übersteht App-Neustarts.
struct Recording: Codable, Equatable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case waiting        // wartet auf erreichbaren Dienst
        case transcribing   // wird gerade hochgeladen/transkribiert
        case done           // Transkript geschrieben
        case failed         // Fehler – bleibt in der Queue, Retry möglich
    }

    var id: UUID
    /// Dateiname der WAV-Datei (z. B. "2026-06-12_14-30-15.wav"); der Ordner kommt
    /// aus den Settings, damit ein Wechsel des Speicherorts alte Einträge nicht bricht.
    var fileName: String
    /// Absoluter Pfad zum Zeitpunkt der Aufnahme (Fallback, falls der Settings-Ordner wechselt).
    var filePath: String
    var recordedAt: Date
    var duration: TimeInterval
    var sourceLabel: String          // "Mikrofon" / "Systemaudio" / "Meeting" – nur Anzeige
    /// Meeting-Modus: zweite Spur (Systemaudio). `fileName`/`filePath` ist dann die
    /// Mikrofon-Spur. Beide werden getrennt transkribiert und zusammengeführt.
    var systemFileName: String?
    var systemFilePath: String?
    var status: Status
    /// Fehlertext der letzten fehlgeschlagenen Transkription (für die Queue-Ansicht).
    var lastError: String?
    /// Pfad des erzeugten Transkript-JSONs, sobald `status == .done`.
    var transcriptPath: String?
    /// ID des erzeugten Transkripts (Verknüpfung Queue-Eintrag ↔ Transkript).
    var transcriptID: UUID?
    /// SHA-256-Hex der Quelldatei (nur für Importe gesetzt). Dient der Duplikat-
    /// Erkennung beim erneuten Drag&Drop/Picker. Optional, damit alte queue.json-
    /// Dateien ohne Hash weiter laden.
    var contentHash: String?
    /// Original-Pfad der Quelldatei vor dem Kopieren in den Audio-Ordner (nur Importe).
    /// Optional, alte queue.json-Dateien haben das Feld nicht.
    var originalSourcePath: String?

    init(
        id: UUID = UUID(),
        fileName: String,
        filePath: String,
        recordedAt: Date,
        duration: TimeInterval,
        sourceLabel: String,
        systemFileName: String? = nil,
        systemFilePath: String? = nil,
        status: Status = .waiting,
        lastError: String? = nil,
        transcriptPath: String? = nil,
        transcriptID: UUID? = nil,
        contentHash: String? = nil,
        originalSourcePath: String? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.filePath = filePath
        self.recordedAt = recordedAt
        self.duration = duration
        self.sourceLabel = sourceLabel
        self.systemFileName = systemFileName
        self.systemFilePath = systemFilePath
        self.status = status
        self.lastError = lastError
        self.transcriptPath = transcriptPath
        self.transcriptID = transcriptID
        self.contentHash = contentHash
        self.originalSourcePath = originalSourcePath
    }

    var fileURL: URL { URL(fileURLWithPath: filePath) }

    /// Meeting-Aufnahme mit getrennter Systemaudio-Spur?
    var isMeeting: Bool { systemFilePath != nil }

    /// URL der Systemaudio-Spur (nur im Meeting-Modus gesetzt).
    var systemFileURL: URL? { systemFilePath.map { URL(fileURLWithPath: $0) } }
}
