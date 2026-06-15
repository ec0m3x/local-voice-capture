import AVFoundation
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

        // Datei in den Audio-Ordner kopieren. Zielname = audioFileName(Date()), damit
        // vorhandene Dateinamen-Konventionen erhalten bleiben. Bei Namenskollision wird
        // die Sekunden-Auflösung durch anhängen von "-1", "-2" usw. ergänzt.
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        let now = Date()
        let targetName = uniqueAudioName(base: FileStore.audioFileName(for: now), in: audioDirectory)
        let targetURL = audioDirectory.appendingPathComponent(targetName)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: targetURL)
        } catch {
            throw ImportError.copyFailed(error.localizedDescription)
        }

        return Recording(
            fileName: targetName,
            filePath: targetURL.path,
            recordedAt: now,
            duration: duration,
            sourceLabel: "Import"
        )
    }

    /// Vergibt einen eindeutigen Dateinamen, falls die Default-Bezeichnung schon existiert.
    /// Suffixe werden vor die Extension gesetzt: "... .wav" → "...-1.wav", "...-2.wav".
    private static func uniqueAudioName(base: String, in directory: URL) -> String {
        let target = directory.appendingPathComponent(base)
        if !FileManager.default.fileExists(atPath: target.path) { return base }
        let ext = (base as NSString).pathExtension
        let stem = (base as NSString).deletingPathExtension
        for index in 1...999 {
            let candidate = "\(stem)-\(index).\(ext)"
            if !FileManager.default.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
                return candidate
            }
        }
        return base
    }
}
