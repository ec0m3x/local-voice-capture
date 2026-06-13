import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

/// Systemaudio-Aufnahme über die **Core-Audio-Process-Tap-API** (macOS 14.2+).
///
/// Im Gegensatz zu ScreenCaptureKit braucht das **keine Bildschirmaufnahme-Berechtigung** –
/// es wird ausschließlich der System-Audio-Ausgang abgegriffen, kein Bildschirminhalt.
/// Aufbau: ein globaler Process-Tap (gesamtes System-Audio) wird in ein privates
/// Aggregat-Gerät gehängt; dessen IO-Block liefert die Audiopuffer, die der
/// `WAVFileWriter` auf 16 kHz/mono/16-bit konvertiert.
@MainActor
final class SystemAudioRecorder: AudioRecorder {
    /// Der IO-Block läuft auf einer Core-Audio-Queue, Start/Stop auf dem MainActor.
    /// Die Box hält Writer **und** Format und baut den PCM-Buffer selbst – so kann der
    /// IO-Block `@Sendable` sein und nur diese Box capturen (sonst Isolations-Crash auf
    /// dem Audio-Thread). `@unchecked Sendable`, Zugriff über Lock serialisiert.
    private final class WriterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var writer: WAVFileWriter?
        private var format: AVAudioFormat?

        func configure(writer: WAVFileWriter?, format: AVAudioFormat?) {
            lock.lock(); defer { lock.unlock() }
            self.writer = writer
            self.format = format
        }

        /// Baut aus der Core-Audio-Bufferliste einen PCM-Buffer (no-copy, nur während
        /// des IO-Blocks gültig) und schreibt ihn synchron – kein Use-after-free.
        func write(bufferList: UnsafePointer<AudioBufferList>) {
            lock.lock(); defer { lock.unlock() }
            guard let format, let writer,
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: bufferList)
            else { return }
            try? writer.write(pcm)
        }

        var duration: TimeInterval {
            lock.lock(); defer { lock.unlock() }
            return writer?.duration ?? 0
        }
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let writerBox = WriterBox()
    private let ioQueue = DispatchQueue(label: "SystemAudioRecorder.coreaudio")

    private(set) var isRecording = false

    func start(outputURL: URL) async throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }

        // 1) Tap-Beschreibung: gesamtes System-Audio (global), nichts ausgeschlossen.
        //    Erster Zugriff löst die TCC-Abfrage für Audio-Aufnahme aus.
        let tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapDescription.name = "LocalVoiceCapture System Audio Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted // System-Ton weiterhin hörbar

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard status == noErr, newTapID != kAudioObjectUnknown else {
            throw AudioRecorderError.systemAudioUnavailable(
                "Process-Tap konnte nicht erstellt werden (OSStatus \(status)). Eventuell wurde die Audio-Aufnahme-Berechtigung verweigert."
            )
        }
        tapID = newTapID

        // 2) Format des Taps lesen.
        var asbd = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        status = AudioObjectGetPropertyData(tapID, &formatAddress, 0, nil, &propSize, &asbd)
        guard status == noErr, let sourceFormat = AVAudioFormat(streamDescription: &asbd) else {
            cleanup()
            throw AudioRecorderError.systemAudioUnavailable("Tap-Format nicht lesbar (OSStatus \(status)).")
        }

        // 3) Privates Aggregat-Gerät, das den Tap enthält.
        let aggregateUID = UUID().uuidString
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "LocalVoiceCapture Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregateID)
        guard status == noErr, newAggregateID != kAudioObjectUnknown else {
            cleanup()
            throw AudioRecorderError.systemAudioUnavailable("Aggregat-Gerät konnte nicht erstellt werden (OSStatus \(status)).")
        }
        aggregateID = newAggregateID

        // 4) Writer (Konvertierung auf 16 kHz/mono/16-bit) + Format in die Box.
        writerBox.configure(
            writer: try WAVFileWriter(outputURL: outputURL, sourceFormat: sourceFormat),
            format: sourceFormat
        )

        // 5) IO-Block installieren. @Sendable (nicht main-actor-isoliert), läuft auf
        //    `ioQueue` und greift nur über die Sendable WriterBox zu – sonst
        //    Isolations-Crash auf dem Core-Audio-Thread.
        let box = writerBox
        let ioBlock: @Sendable (
            UnsafePointer<AudioTimeStamp>,
            UnsafePointer<AudioBufferList>,
            UnsafePointer<AudioTimeStamp>,
            UnsafeMutablePointer<AudioBufferList>,
            UnsafePointer<AudioTimeStamp>
        ) -> Void = { _, inInputData, _, _, _ in
            box.write(bufferList: inInputData)
        }
        var newProcID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregateID, ioQueue, ioBlock)
        guard status == noErr, let procID = newProcID else {
            cleanup()
            throw AudioRecorderError.systemAudioUnavailable("Audio-IO konnte nicht eingerichtet werden (OSStatus \(status)).")
        }
        ioProcID = procID

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else {
            cleanup()
            throw AudioRecorderError.systemAudioUnavailable("Audio-Aufnahme konnte nicht gestartet werden (OSStatus \(status)).")
        }

        isRecording = true
    }

    func stop() async -> TimeInterval {
        let duration = writerBox.duration
        cleanup()
        isRecording = false
        return duration
    }

    /// Baut den Core-Audio-Graphen vollständig und in der richtigen Reihenfolge ab.
    private func cleanup() {
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        writerBox.configure(writer: nil, format: nil) // AVAudioFile finalisiert beim Freigeben.
    }
}
