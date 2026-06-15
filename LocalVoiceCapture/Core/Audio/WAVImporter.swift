import AVFoundation
import CryptoKit
import Foundation

/// Importiert bestehende WAV-Dateien (z. B. aus früheren Aufnahmen, externen Quellen)
/// in die App. Die Datei wird in den konfigurierten Audio-Ordner kopiert, damit sie
/// den App-Neustart und ein Verschieben der Originaldatei übersteht.
///
/// UI-frei: liefert ein fertiges `Recording`-Objekt, das der Aufrufer (AppState) in
/// die Queue einreiht. So bleibt die Android-Portierung später eine 1:1-Übertragung.
enum WAVImporter {

    enum ImportError: LocalizedError {
        case unsupportedFormat(String)
        case unreadable(String)
        case copyFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedFormat(let path):
                return "Nur .wav-Dateien können importiert werden (\(URL(fileURLWithPath: path).lastPathComponent))."
            case .unreadable(let message):
                return "WAV-Datei konnte nicht gelesen werden: \(message)"
            case .copyFailed(let message):
                return "WAV-Datei konnte nicht in den Audio-Ordner kopiert werden: \(message)"
            }
        }
    }

    /// True, wenn die Datei eine WAV ist (Extension `.wav` oder `.wave`, case-insensitive).
    /// Andere Endungen werden vom Drop-Target gar nicht erst akzeptiert – diese Funktion
    /// ist nur ein Fallback für Programmatische Aufrufe.
    static func isWAV(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "wav" || ext == "wave"
    }

    /// Importiert eine WAV-Datei: kopiert sie in den Audio-Ordner, liest die Dauer aus
    /// dem WAV-Header und liefert ein fertiges `Recording` mit Status `waiting`.
    /// Der `sourceLabel` wird auf "Import" gesetzt, damit der Nutzer in der Queue sieht,
    /// dass der Eintrag nicht von einer Live-Aufnahme stammt.
    ///
    /// Berechnet zusätzlich einen SHA-256-Hash über die Quelldatei und speichert den
    /// Original-Pfad im Recording – beides dient der Duplikat-Erkennung beim nächsten
    /// Import derselben Datei.
    static func importWAV(
        from sourceURL: URL,
        into audioDirectory: URL
    ) throws -> Recording {
        guard isWAV(sourceURL) else {
            throw ImportError.unsupportedFormat(sourceURL.path)
        }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ImportError.unreadable("Datei nicht gefunden: \(sourceURL.path)")
        }

        // Dauer aus dem WAV-Header lesen. AVAudioFile unterstützt beliebige PCM-Variationen
        // (16/24/32 bit, 44.1/48/16 kHz, mono/stereo) – der Server konvertiert sowieso
        // intern auf 16 kHz mono, deshalb müssen wir die Datei nicht selbst umwandeln.
        let duration: TimeInterval
        do {
            let audioFile = try AVAudioFile(forReading: sourceURL)
            let sampleRate = audioFile.fileFormat.sampleRate
            guard sampleRate > 0 else {
                throw ImportError.unreadable("Sample-Rate ist 0 – beschädigte WAV?")
            }
            duration = Double(audioFile.length) / sampleRate
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }

        // Datei in den Audio-Ordner kopieren. Den **Original-Dateinamen** der
        // Quelldatei beibehalten – der Nutzer hat die Datei nicht umsonst
        // sinnvoll benannt. Bei Namenskollision (z. B. zwei "aufnahme.wav" aus
        // verschiedenen Ordnern) wird "_2", "_3" … angehängt.
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let now = Date()
        let baseName = sanitizeImportName(sourceURL.lastPathComponent)
        let targetName = uniqueImportName(base: baseName, in: audioDirectory)
        let targetURL = audioDirectory.appendingPathComponent(targetName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: targetURL)
        } catch {
            throw ImportError.copyFailed(error.localizedDescription)
        }

        // SHA-256 über die Quelldatei. Wird vom Duplikat-Check in AppState/Queue
        // verwendet, um identische Dateien auch unter anderem Namen/Pfad zu erkennen.
        let hash = (try? sha256Hex(of: sourceURL)) ?? ""

        return Recording(
            fileName: targetName,
            filePath: targetURL.path,
            recordedAt: now,
            duration: duration,
            sourceLabel: "Import",
            contentHash: hash.isEmpty ? nil : hash,
            originalSourcePath: sourceURL.path
        )
    }

    /// SHA-256-Hexdigest der Datei. Liest die Datei in 1-MB-Chunks, damit auch große
    /// WAVs nicht komplett in den RAM geladen werden. Liefert nil bei Lesefehlern –
    /// der Aufrufer behandelt das als „kein Hash verfügbar" und verzichtet auf den
    /// Inhalts-basierten Duplikat-Check (Pfad-Check greift weiterhin).
    static func sha256Hex(of url: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw ImportError.unreadable("Datei konnte nicht geöffnet werden: \(url.path)")
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1024 * 1024
        while true {
            let chunk = try autoreleasepool { () throws -> Data in
                try handle.read(upToCount: chunkSize) ?? Data()
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Sanftes Bereinigen des Dateinamens aus der Drop-Quelle: nur offensichtlich
    /// gefährliche Zeichen werden ersetzt, damit die Datei in macOS-Finder und allen
    /// Sync-Diensten (iCloud, Dropbox) akzeptiert wird. Punkte/Unterstriche bleiben
    /// erhalten, weil sie in WAV-Dateinamen häufig vorkommen und lesbar sind.
    private static func sanitizeImportName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?*\"<>|\0")
        let replacement: UnicodeScalar = "_"
        let scalars = name.unicodeScalars.map { forbidden.contains($0) ? replacement : $0 }
        let result = String(String.UnicodeScalarView(scalars))
        return result.isEmpty ? "import.wav" : result
    }

    /// Vergibt einen eindeutigen Dateinamen, falls der Name schon existiert.
    /// Suffix wird vor die Extension gesetzt: "aufnahme.wav" → "aufnahme_2.wav",
    /// "aufnahme_3.wav" usw. (Underscore statt Dash, damit der Name im Finder
    /// ohne Escape-Sequenzen lesbar bleibt.)
    private static func uniqueImportName(base: String, in directory: URL) -> String {
        let target = directory.appendingPathComponent(base)
        if !FileManager.default.fileExists(atPath: target.path) { return base }
        let nsBase = base as NSString
        let ext = nsBase.pathExtension
        let stem = nsBase.deletingPathExtension
        for index in 2...999 {
            let candidate = "\(stem)_\(index).\(ext)"
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        return base
    }
}
