import AVFoundation
import Foundation
import ScreenCaptureKit

/// Systemaudio-Aufnahme über ScreenCaptureKit (Spezifikation §2).
///
/// Berechtigung: ScreenCaptureKit erfordert die TCC-Berechtigung „Bildschirm- &
/// Systemaudio-Aufnahme". Der erste Zugriff auf `SCShareableContent` löst den
/// System-Dialog aus; bei Verweigerung wirft `start()` einen verständlichen Fehler
/// mit Hinweis auf die Systemeinstellungen.
@MainActor
final class SystemAudioRecorder: NSObject, AudioRecorder {
    /// Der Sample-Handler läuft auf einer Hintergrund-Queue, Start/Stop auf dem
    /// MainActor – der Writer wird deshalb über eine lock-geschützte Box geteilt.
    private final class WriterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var writer: WAVFileWriter?

        func set(_ writer: WAVFileWriter?) {
            lock.lock(); defer { lock.unlock() }
            self.writer = writer
        }

        func write(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            try? writer?.write(buffer)
        }

        var duration: TimeInterval {
            lock.lock(); defer { lock.unlock() }
            return writer?.duration ?? 0
        }
    }

    private var stream: SCStream?
    private let writerBox = WriterBox()
    private let sampleQueue = DispatchQueue(label: "SystemAudioRecorder.samples")

    private(set) var isRecording = false

    func start(outputURL: URL) async throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }

        // Löst bei Bedarf den TCC-Dialog aus; wirft, wenn der Zugriff fehlt.
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw AudioRecorderError.systemAudioPermissionDenied
        }
        guard let display = content.displays.first else {
            throw AudioRecorderError.noDisplayFound
        }

        // Wir wollen nur Audio; Video wird auf Minimalwerte konfiguriert, da SCStream
        // ohne Content-Filter/Video-Konfiguration nicht startet.
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)

        // Quellformat entspricht der Stream-Konfiguration (Float32, deinterleaved).
        guard let sourceFormat = AVAudioFormat(
            standardFormatWithSampleRate: 48_000,
            channels: 2
        ) else { throw AudioRecorderError.noDisplayFound }
        writerBox.set(try WAVFileWriter(outputURL: outputURL, sourceFormat: sourceFormat))

        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()

        self.stream = stream
        isRecording = true
    }

    func stop() async -> TimeInterval {
        if let stream {
            try? await stream.stopCapture()
        }
        let duration = writerBox.duration
        stream = nil
        writerBox.set(nil) // AVAudioFile finalisiert die Datei beim Freigeben.
        isRecording = false
        return duration
    }
}

extension SystemAudioRecorder: SCStreamOutput {
    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio, sampleBuffer.isValid else { return }
        guard let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)

        // CMSampleBuffer ohne Kopie in einen AVAudioPCMBuffer überführen.
        try? sampleBuffer.withAudioBufferList { audioBufferList, _ in
            guard let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                bufferListNoCopy: audioBufferList.unsafePointer
            ) else { return }
            writerBox.write(pcmBuffer)
        }
    }
}
