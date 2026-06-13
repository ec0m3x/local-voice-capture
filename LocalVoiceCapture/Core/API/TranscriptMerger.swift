import Foundation

/// Führt die beiden Transkripte einer Meeting-Aufnahme (Mikrofon-Spur + Systemaudio-Spur)
/// zu einem einzigen, sprecher-gelabelten Transkript zusammen.
///
/// Beide Spuren starten zum selben Zeitpunkt (t = 0), ihre Segment-Zeitstempel sind
/// also auf derselben Zeitachse. Das Mergen ist damit ein einfaches Zusammenfügen +
/// Sortieren nach Startzeit:
///   - Mic-Segmente → fest dein Name (am Mikrofon bist nur du; keine Diarisierung nötig).
///   - System-Segmente → die diarisierten Remote-Sprecher (SPEAKER_00 …), unverändert.
enum TranscriptMerger {

    /// Überschreibt den Sprecher aller Segmente (für die Mic-Spur = du).
    static func relabel(_ segments: [TranscriptSegment], speaker: String) -> [TranscriptSegment] {
        segments.map {
            TranscriptSegment(speaker: speaker, start: $0.start, end: $0.end, text: $0.text)
        }
    }

    /// Mergt die (bereits gelabelten) Segmente beider Spuren zu einem Ergebnis.
    /// `numSpeakers` = Anzahl distinkter Sprecher über beide Spuren hinweg.
    static func merge(
        userSegments: [TranscriptSegment],
        systemSegments: [TranscriptSegment],
        language: String?
    ) -> TranscriptionResult {
        // Stabil nach Startzeit sortieren (bei Gleichstand bleibt die Eingabereihenfolge:
        // Mic-Segmente zuerst). `sorted(by:)` von Swift ist nicht garantiert stabil, daher
        // über den Index entscheiden.
        let combined = (userSegments + systemSegments).enumerated().sorted { lhs, rhs in
            if lhs.element.start == rhs.element.start { return lhs.offset < rhs.offset }
            return lhs.element.start < rhs.element.start
        }.map(\.element)

        let speakers = Set(combined.compactMap(\.speaker))
        return TranscriptionResult(
            segments: combined,
            language: language,
            numSpeakers: speakers.isEmpty ? nil : speakers.count
        )
    }
}
