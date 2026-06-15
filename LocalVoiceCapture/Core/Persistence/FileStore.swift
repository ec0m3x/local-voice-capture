import Foundation

/// Zentrale Dateiverwaltung: App-Support-Pfade, Namenskonvention der Audiodateien,
/// Lesen/Schreiben der Transkript-JSONs und Security-Scoped-Bookmark-Handling für
/// vom Nutzer gewählte Ordner (Sandbox).
final class FileStore: @unchecked Sendable {
    static let shared = FileStore()

    private let fileManager = FileManager.default
    /// Für Tests: alternatives Basisverzeichnis statt App Support.
    private let baseDirectoryOverride: URL?

    init(baseDirectoryOverride: URL? = nil) {
        self.baseDirectoryOverride = baseDirectoryOverride
    }

    /// App-Support-Basisordner: ~/Library/Application Support/LocalVoiceCapture
    /// (in der Sandbox entsprechend im App-Container).
    var appSupportDirectory: URL {
        if let baseDirectoryOverride {
            try? fileManager.createDirectory(at: baseDirectoryOverride, withIntermediateDirectories: true)
            return baseDirectoryOverride
        }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("LocalVoiceCapture", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var defaultAudioDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var defaultTranscriptDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Transcripts", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var defaultExportDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Exports", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var queueFileURL: URL {
        appSupportDirectory.appendingPathComponent("queue.json")
    }

    // MARK: - Namenskonvention

    /// Audiodatei-Name für Live-Aufnahmen: lesbar UND chronologisch sortierbar.
    /// Format: "Aufnahme_2026-06-16_14-30_Uhr.wav".
    /// - "Aufnahme_" vorne, damit alle eigenen Aufnahmen in Finder/Listings zusammenstehen.
    /// - ISO-Datum mit Bindestrichen: alphabetische Sortierung = chronologische Sortierung.
    /// - 24-h-Zeit mit "Uhr" als Suffix, damit die Datei auch für Nicht-Techies lesbar ist.
    static func audioFileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let stamp = formatter.string(from: date)
        return "Aufnahme_\(stamp)_Uhr.wav"
    }

    // MARK: - Nutzer-gewählte Ordner (Security-Scoped Bookmarks)

    /// Erzeugt ein Bookmark für einen vom Nutzer (NSOpenPanel) gewählten Ordner,
    /// damit die Sandbox-Berechtigung App-Neustarts übersteht.
    func bookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Löst ein gespeichertes Bookmark auf und startet den Security-Scope.
    /// Der Scope bleibt für die Lebensdauer der App offen (bewusst einfach gehalten;
    /// es geht nur um zwei langlebige Zielordner).
    func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }

    /// Effektiver Audio-Zielordner laut Settings (Fallback: App-Support).
    func audioDirectory(settings: AppSettings) -> URL {
        if let bookmark = settings.audioDirectoryBookmark, let url = resolveBookmark(bookmark) {
            return url
        }
        if let path = settings.audioDirectoryPath {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultAudioDirectory
    }

    /// Effektiver Transkript-Zielordner laut Settings (Fallback: App-Support).
    func transcriptDirectory(settings: AppSettings) -> URL {
        if let bookmark = settings.transcriptDirectoryBookmark, let url = resolveBookmark(bookmark) {
            return url
        }
        if let path = settings.transcriptDirectoryPath {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultTranscriptDirectory
    }

    /// Effektiver Export-Zielordner laut Settings (Fallback: App-Support).
    func exportDirectory(settings: AppSettings) -> URL {
        if let bookmark = settings.exportDirectoryBookmark, let url = resolveBookmark(bookmark) {
            return url
        }
        if let path = settings.exportDirectoryPath {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultExportDirectory
    }

    /// Schreibt einen Export-Text (Text/Markdown) in `directory`. `name` ohne Endung,
    /// `fileExtension` z. B. "txt"/"md". Liefert die geschriebene URL.
    @discardableResult
    func writeExport(_ content: String, name: String, fileExtension: String, to directory: URL) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = Self.sanitizedFileName(name)
        let url = directory.appendingPathComponent(safeName).appendingPathExtension(fileExtension)
        try content.data(using: .utf8)?.write(to: url, options: .atomic)
        return url
    }

    // MARK: - Transkripte

    private static func transcriptEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func transcriptDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Schreibt ein Transkript als JSON. `name` ist der vom Nutzer gewählte
    /// Transkript-Name (ohne Endung); Default ist der Audio-Basisname.
    @discardableResult
    func writeTranscript(_ transcript: Transcript, name: String, to directory: URL) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = Self.sanitizedFileName(name)
        let url = directory.appendingPathComponent(safeName).appendingPathExtension("json")
        let data = try Self.transcriptEncoder().encode(transcript)
        try data.write(to: url, options: .atomic)
        return url
    }

    func readTranscript(at url: URL) throws -> Transcript {
        let data = try Data(contentsOf: url)
        return try Self.transcriptDecoder().decode(Transcript.self, from: data)
    }

    /// Entfernt Zeichen, die in Dateinamen problematisch sind.
    static func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Transkript" : cleaned
    }

    // MARK: - Queue-Persistenz (von TranscriptionQueue genutzt)

    func writeQueue(_ recordings: [Recording]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(recordings)
        // Atomar schreiben: Die Queue darf bei einem Crash nie korrupt sein.
        try data.write(to: queueFileURL, options: .atomic)
    }

    func readQueue() -> [Recording] {
        guard let data = try? Data(contentsOf: queueFileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Recording].self, from: data)) ?? []
    }
}
