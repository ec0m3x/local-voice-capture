import Foundation

/// Das gespeicherte Transkript-JSON – bewusst schlank und LLM-freundlich gehalten
/// (keine Zusammenfassung, keine Tags). Schema laut Spezifikation:
/// transcript, segments[], speaker_names, num_speakers, recording_date, model, language.
struct Transcript: Codable, Equatable, Identifiable, Sendable {
    /// Stabile interne ID (nicht Teil des Spezifikations-Schemas, aber nötig,
    /// um Transkripte im Dashboard eindeutig zu referenzieren).
    var id: UUID
    /// Vollständiger Fließtext; bei jedem Sprecherwechsel mit Label-Präfix
    /// ("Jürgen: …"). Wird aus `segments` + `speakerNames` generiert.
    var transcript: String
    var segments: [TranscriptSegment]
    /// Nutzer-Zuordnung generisches Label → eigener Name (z. B. "SPEAKER_00" → "Jürgen").
    var speakerNames: [String: String]
    /// Erkannte Sprecheranzahl; `nil` im Fallback-Modus ohne Diarisierung.
    var numSpeakers: Int?
    var recordingDate: Date
    /// Für die Transkription verwendetes Modell (z. B. "large-v3").
    var model: String
    var language: String

    enum CodingKeys: String, CodingKey {
        case id
        case transcript
        case segments
        case speakerNames = "speaker_names"
        case numSpeakers = "num_speakers"
        case recordingDate = "recording_date"
        case model
        case language
    }

    /// Anzeigename eines Sprecher-Labels unter Berücksichtigung der Nutzer-Umbenennung.
    func displayName(for speaker: String?) -> String? {
        guard let speaker else { return nil }
        return speakerNames[speaker] ?? speaker
    }

    /// Generiert den Fließtext aus den Segmenten: Label-Präfix nur bei Sprecherwechsel,
    /// damit der Text für Mensch und LLM gut lesbar bleibt.
    static func flattenedText(segments: [TranscriptSegment], speakerNames: [String: String]) -> String {
        var parts: [String] = []
        var lastSpeaker: String? = nil
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let speaker = segment.speaker, speaker != lastSpeaker {
                let name = speakerNames[speaker] ?? speaker
                parts.append("\(name): \(text)")
                lastSpeaker = speaker
            } else {
                parts.append(text)
            }
        }
        return parts.joined(separator: "\n")
    }

    /// Aktualisiert die Sprecher-Zuordnung und regeneriert den Fließtext.
    mutating func renameSpeaker(_ label: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            speakerNames.removeValue(forKey: label)
        } else {
            speakerNames[label] = trimmed
        }
        transcript = Self.flattenedText(segments: segments, speakerNames: speakerNames)
    }

    /// Alle im Transkript vorkommenden generischen Sprecher-Labels, in Auftritts-Reihenfolge.
    var speakerLabels: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for segment in segments {
            if let speaker = segment.speaker, seen.insert(speaker).inserted {
                ordered.append(speaker)
            }
        }
        return ordered
    }
}
