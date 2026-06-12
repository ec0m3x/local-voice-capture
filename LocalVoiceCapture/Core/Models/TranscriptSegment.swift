import Foundation

/// Ein einzelnes, sprecher-attribuiertes Segment eines Transkripts.
/// `speaker` ist optional: Im OpenAI-kompatiblen Fallback-Modus (ohne Diarisierung)
/// liefert der Dienst keine Sprecher-Labels – dann gibt es genau ein Segment ohne Sprecher.
struct TranscriptSegment: Codable, Equatable, Identifiable, Sendable {
    /// Generisches Label des Dienstes (z. B. "SPEAKER_00"). Bleibt auch nach dem
    /// Umbenennen durch den Nutzer unverändert – die Zuordnung zu eigenen Namen
    /// liegt in `Transcript.speakerNames` (verlustfrei umbenennbar).
    var speaker: String?
    /// Start-/End-Zeitstempel in Sekunden relativ zum Aufnahmebeginn.
    var start: Double
    var end: Double
    var text: String

    var id: String { "\(start)-\(end)-\(speaker ?? "-")" }

    enum CodingKeys: String, CodingKey {
        case speaker, start, end, text
    }
}
