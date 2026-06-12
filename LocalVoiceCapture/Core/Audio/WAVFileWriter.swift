import AVFoundation
import Foundation

/// Schreibt PCM-Buffer beliebigen Eingangsformats in eine WAV-Datei mit
/// **16 kHz, mono, 16-bit PCM**.
///
/// Format-Begründung (Spezifikation §2): Whisper-basierte Modelle arbeiten intern
/// mit 16-kHz-Mono-Audio. Höhere Sampleraten oder Stereo bringen keine bessere
/// Erkennung, kosten aber Upload-Zeit und Speicher; verlustbehaftete Codecs (AAC/MP3)
/// können die Erkennung dagegen verschlechtern. WAV/16k/mono/16-bit ist damit das
/// qualitativ beste und gleichzeitig kompakteste Format für die STT-Pipeline.
final class WAVFileWriter {
    static let targetSampleRate: Double = 16_000

    private let audioFile: AVAudioFile
    private let converter: AVAudioConverter
    private let sourceFormat: AVAudioFormat
    private let targetFormat: AVAudioFormat
    private(set) var framesWritten: AVAudioFramePosition = 0

    /// Aufnahmedauer in Sekunden (aus den tatsächlich geschriebenen Frames).
    var duration: TimeInterval {
        Double(framesWritten) / Self.targetSampleRate
    }

    init(outputURL: URL, sourceFormat: AVAudioFormat) throws {
        self.sourceFormat = sourceFormat

        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw NSError(domain: "WAVFileWriter", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Zielformat (16 kHz mono PCM) konnte nicht erstellt werden."
            ])
        }
        targetFormat = target

        guard let converter = AVAudioConverter(from: sourceFormat, to: target) else {
            throw NSError(domain: "WAVFileWriter", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Audio-Konverter konnte nicht erstellt werden."
            ])
        }
        self.converter = converter

        // AVAudioFile leitet das Containerformat (WAVE) aus der .wav-Endung ab.
        audioFile = try AVAudioFile(
            forWriting: outputURL,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.targetSampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ],
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
    }

    /// Konvertiert einen Eingangs-Buffer (Downmix + Resampling) und hängt ihn an die Datei an.
    func write(_ buffer: AVAudioPCMBuffer) throws {
        let ratio = Self.targetSampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return
        }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: outBuffer, error: &conversionError) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }

        if let conversionError { throw conversionError }
        guard status != .error, outBuffer.frameLength > 0 else { return }

        try audioFile.write(from: outBuffer)
        framesWritten += AVAudioFramePosition(outBuffer.frameLength)
    }
}
