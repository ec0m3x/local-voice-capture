import XCTest
@testable import LocalVoiceCapture

final class FileStoreTests: XCTestCase {
    private var tempDir: URL!
    private var fileStore: FileStore!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileStoreTests-\(UUID().uuidString)", isDirectory: true)
        fileStore = FileStore(baseDirectoryOverride: tempDir)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    // MARK: - Namenskonvention

    func testAudioFileNameMatchesSpecification() {
        var components = DateComponents()
        components.year = 2026; components.month = 6; components.day = 12
        components.hour = 14; components.minute = 30; components.second = 15
        let date = Calendar.current.date(from: components)!

        XCTAssertEqual(FileStore.audioFileName(for: date), "2026-06-12_14-30-15.wav")
    }

    func testSanitizedFileNameRemovesInvalidCharacters() {
        XCTAssertEqual(FileStore.sanitizedFileName("Meeting: Q3/Planung?"), "Meeting- Q3-Planung-")
        XCTAssertEqual(FileStore.sanitizedFileName("   "), "Transkript")
    }

    // MARK: - Queue-Persistenz

    func testQueueRoundtripSurvivesRestart() throws {
        let recordings = [
            Recording(
                fileName: "2026-06-12_14-30-15.wav",
                filePath: "/tmp/2026-06-12_14-30-15.wav",
                recordedAt: Date(timeIntervalSince1970: 1_780_000_000),
                duration: 42,
                sourceLabel: "Mikrofon",
                status: .waiting
            ),
            Recording(
                fileName: "2026-06-12_15-00-00.wav",
                filePath: "/tmp/2026-06-12_15-00-00.wav",
                recordedAt: Date(timeIntervalSince1970: 1_780_001_800),
                duration: 10,
                sourceLabel: "Systemaudio",
                status: .failed,
                lastError: "HTTP 500"
            )
        ]

        try fileStore.writeQueue(recordings)
        // "Neustart": neuer FileStore auf demselben Verzeichnis.
        let restored = FileStore(baseDirectoryOverride: tempDir).readQueue()

        XCTAssertEqual(restored, recordings)
    }

    func testReadQueueReturnsEmptyWhenFileMissing() {
        XCTAssertEqual(fileStore.readQueue(), [])
    }

    // MARK: - Transkript-Dateien

    func testWriteAndReadTranscriptRoundtrip() throws {
        let transcript = Transcript(
            id: UUID(),
            transcript: "SPEAKER_00: Hallo.",
            segments: [TranscriptSegment(speaker: "SPEAKER_00", start: 0, end: 1, text: "Hallo.")],
            speakerNames: [:],
            numSpeakers: 1,
            recordingDate: Date(timeIntervalSince1970: 1_780_000_000),
            model: "large-v3",
            language: "de"
        )

        let url = try fileStore.writeTranscript(
            transcript,
            name: "2026-06-12_14-30-15",
            to: fileStore.defaultTranscriptDirectory
        )
        let restored = try fileStore.readTranscript(at: url)

        XCTAssertEqual(restored, transcript)
        XCTAssertEqual(url.lastPathComponent, "2026-06-12_14-30-15.json")
    }
}
