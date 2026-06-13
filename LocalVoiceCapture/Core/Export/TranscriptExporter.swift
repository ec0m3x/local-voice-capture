import Foundation

/// Export-Formate für Transkripte (Nutzer-Auswahl: Text + Markdown).
enum TranscriptExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case text
    case markdown

    var id: String { rawValue }
    var fileExtension: String { self == .text ? "txt" : "md" }
    var label: String { self == .text ? "Text (.txt)" : "Markdown (.md)" }
}

/// Wandelt ein Transkript in exportierbaren Text um. Sprecher-Labels werden über
/// `speakerNames` aufgelöst; aufeinanderfolgende Segmente desselben Sprechers werden
/// zu einem Absatz zusammengefasst. Ohne Zeitstempel (Nutzer-Wahl), gut lesbar.
/// UI-frei und damit unit-testbar.
enum TranscriptExporter {

    static func export(_ transcript: Transcript, title: String, format: TranscriptExportFormat) -> String {
        let paragraphs = groupedParagraphs(transcript)
        switch format {
        case .text:     return textDocument(transcript, title: title, paragraphs: paragraphs)
        case .markdown: return markdownDocument(transcript, title: title, paragraphs: paragraphs)
        }
    }

    /// Ein Absatz pro Sprecher-Block: aufeinanderfolgende Segmente desselben (Anzeige-)
    /// Sprechers werden zu einem Text zusammengezogen.
    private static func groupedParagraphs(_ transcript: Transcript) -> [(speaker: String?, text: String)] {
        var result: [(speaker: String?, text: String)] = []
        for segment in transcript.segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let speaker = transcript.displayName(for: segment.speaker)
            if let last = result.last, last.speaker == speaker {
                result[result.count - 1].text += " " + text
            } else {
                result.append((speaker, text))
            }
        }
        return result
    }

    private static func metadataLine(_ t: Transcript) -> String {
        let date = t.recordingDate.formatted(date: .long, time: .shortened)
        var parts = ["Aufgenommen: \(date)", "Modell: \(t.model)", "Sprache: \(t.language)"]
        if let speakers = t.numSpeakers { parts.append("Sprecher: \(speakers)") }
        return parts.joined(separator: " · ")
    }

    private static func textDocument(
        _ t: Transcript,
        title: String,
        paragraphs: [(speaker: String?, text: String)]
    ) -> String {
        let header = "\(title)\n\(metadataLine(t))"
        let body = paragraphs.map { p -> String in
            if let speaker = p.speaker { return "\(speaker): \(p.text)" }
            return p.text
        }.joined(separator: "\n\n")
        return body.isEmpty ? header + "\n" : header + "\n\n" + body + "\n"
    }

    private static func markdownDocument(
        _ t: Transcript,
        title: String,
        paragraphs: [(speaker: String?, text: String)]
    ) -> String {
        let header = "# \(title)\n\n_\(metadataLine(t))_"
        let body = paragraphs.map { p -> String in
            if let speaker = p.speaker { return "**\(speaker):** \(p.text)" }
            return p.text
        }.joined(separator: "\n\n")
        return body.isEmpty ? header + "\n" : header + "\n\n" + body + "\n"
    }
}
