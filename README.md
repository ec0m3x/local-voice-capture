# Local Voice Capture

Native macOS-App (SwiftUI + AppKit) zum Aufnehmen, lokalen Speichern und Transkribieren
von Audio über einen **selbst gehosteten, diarisierungsfähigen Whisper-Dienst** – plus
**Live-Transkription on-device** über Apples natives `SpeechAnalyzer`/`SpeechTranscriber`.

- **Zielplattform:** macOS 26+, Apple Silicon only
- **Floating Button** (always-on-top): Start/Stop, Modus-Wahl (Aufnahme / Live), Status, Dashboard-Zugriff
- **Queue mit Health-Check:** Aufnahmen werden gepuffert und automatisch transkribiert,
  sobald der Dienst erreichbar ist (Check alle 15 Minuten + bei Start und nach jeder Aufnahme).
  Die Queue ist persistent und verliert nichts.
- **Transkripte:** JSON mit Sprecher-Segmenten; Sprecher lassen sich im Dashboard umbenennen.

## Build

```bash
brew install xcodegen
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app xcodebuild -project LocalVoiceCapture.xcodeproj \
  -scheme LocalVoiceCapture -configuration Debug build
```

Tests: `… xcodebuild -scheme LocalVoiceCapture test`

## Berechtigungen

| Funktion | Berechtigung | Wann gefragt |
| --- | --- | --- |
| Mikrofonaufnahme | Mikrofon (TCC) | beim ersten Aufnahme-Start |
| Systemaudio | Audio-Aufnahme (TCC, via Core-Audio-Process-Tap) – **keine** Bildschirmaufnahme | beim ersten Start einer Systemaudio-Aufnahme |
| Meeting (Mikrofon + Systemaudio) | Mikrofon **und** Audio-Aufnahme | beim ersten Start einer Meeting-Aufnahme |
| Benachrichtigungen | Mitteilungen | beim App-Start |

Wird eine Berechtigung verweigert, zeigt die App einen Hinweis mit dem passenden Pfad
in den Systemeinstellungen; die Queue verliert dabei nichts.

### Audioquellen

Im Wizard und in den Einstellungen wählbar:

- **Mikrofon** – nur die eigene Stimme / Raumton.
- **Systemaudio** – nur der System-Sound (z. B. Remote-Teilnehmer eines Online-Meetings über Lautsprecher/Kopfhörer).
- **Meeting (Mikrofon + Systemaudio, getrennt)** – der empfohlene Modus für Meeting-Mitschnitte (Teams/Zoom). Mic und Systemaudio werden **getrennt** in zwei WAV-Dateien aufgenommen (nicht gemischt).

Warum getrennt statt gemischt: Bei einem Mono-Mix müsste die Diarisierung *alle* Stimmen – inkl. der
eigenen – rein akustisch aus einem Kanal trennen, was fehleranfällig ist. Getrennt aufgenommen ist die
**Mic-Spur eindeutig „du"** (bekommt direkt deinen Namen, keine Diarisierung nötig), und nur die
**Systemaudio-Spur** muss diarisiert werden (die Remote-Teilnehmer). Beide Spuren starten zum selben
Zeitpunkt; ihre Transkripte werden serverseitig erzeugt und anschließend per Zeitstempel zu **einem**
Transkript zusammengeführt (`TranscriptMerger`). Im Dashboard sind die generischen Remote-Labels
(`SPEAKER_00` …) wie gewohnt umbenennbar; dein Name lässt sich unter Einstellungen → „Dein Name" setzen.

Technisch: Mikrofon via `AVAudioEngine`, Systemaudio via `ScreenCaptureKit`, beide als WAV
16 kHz/mono/16-bit. Ein Meeting-Queue-Eintrag lädt beide Spuren hoch (jeweils diarisiert) und mergt
das Ergebnis zu einem Transkript.

## Transkriptions-Backend (separater Dienst, nicht Teil der App)

Die App ist **nur Client**. Erwartet wird ein diarisierungsfähiger Whisper-Dienst
(z. B. **WhisperX** oder **whisper-diarization** mit `large-v3` + Pyannote, als Docker
auf einem GPU-Node). Da solche Dienste kein einheitliches API-Format haben, ist das
Format als **Backend-Profil** konfigurierbar (Settings → Transkriptions-Dienst).

### Profil „Diarization-Dienst" (Standard) – verifizierter Vertrag

```
GET  {endpoint}/health                    → Health-Check (200)
GET  {endpoint}/v1/models                 → Modell-Listing, OpenAI-Format (Bearer-Auth):
                                             { "object": "list", "data": [{ "id": "large-v3", … }] }
POST {endpoint}/v1/audio/transcriptions   → multipart/form-data:
                                             file (WAV), model, language,
                                             response_format=diarized_json  ← Pflicht für Diarisierung!
```

`/models` (ohne `v1`) und `/` liefern 404 – nicht dafür nutzen. Response des Transkriptions-Endpoints:

```json
{
  "text": "Hallo zusammen … Guten Morgen!",
  "language": "de",
  "duration": 7.1,
  "usage": { "type": "duration", "seconds": 7 },
  "segments": [
    { "id": 0, "type": "speech", "speaker": "SPEAKER_00", "start": 0.0, "end": 4.2, "text": "Hallo zusammen …" },
    { "id": 1, "type": "speech", "speaker": "SPEAKER_01", "start": 4.5, "end": 7.1, "text": "Guten Morgen!" }
  ]
}
```

`num_speakers` liefert der Dienst **nicht** – die App leitet die Sprecherzahl aus den
distinkten `speaker`-Labels ab. Zusatzfelder (`id`, `type`, `usage`, `duration`) werden
ignoriert. Weicht ein anderer Dienst ab, reicht eine Anpassung an genau zwei Stellen:
`Core/API/BackendProfile.swift` (Pfade/Formfelder) und
`Core/API/TranscriptionResponseMapper.swift` (Feld-Mapping der Response).

### Profil „OpenAI-kompatibel" (Fallback, ohne Diarisierung)

`POST {endpoint}/v1/audio/transcriptions` (multipart: file, model, language,
response_format=verbose_json). Funktioniert mit jedem OpenAI-kompatiblen STT-Server.
Das Transkript enthält dann Segmente ohne Sprecher-Label und `num_speakers: null`.

## Transkript-Format

```json
{
  "transcript": "Jürgen: Hallo zusammen …\nSPEAKER_01: Guten Morgen!",
  "segments": [
    { "speaker": "SPEAKER_00", "start": 0.0, "end": 4.2, "text": "Hallo zusammen …" }
  ],
  "speaker_names": { "SPEAKER_00": "Jürgen" },
  "num_speakers": 2,
  "recording_date": "2026-06-12T14:30:15Z",
  "model": "large-v3",
  "language": "de"
}
```

`segments` behält immer die generischen Labels des Dienstes; Umbenennungen liegen in
`speaker_names`, und `transcript` (Fließtext mit Label-Präfix bei jedem Sprecherwechsel)
wird daraus generiert – Umbenennen ist dadurch verlustfrei.

## Audioformat

Aufnahmen werden als **WAV, 16 kHz, mono, 16-bit PCM** gespeichert
(`Core/Audio/WAVFileWriter.swift`): Whisper arbeitet intern mit 16-kHz-Mono;
mehr Samplerate/Kanäle bringt nichts, verlustbehaftete Codecs schaden der Erkennung.
Dateiname: `yyyy-MM-dd_HH-mm-ss.wav`.

## Architektur

```
LocalVoiceCapture/
├── App/    – Einstieg + AppState (Fassade Core ↔ UI)
├── Core/   – UI-frei, für spätere Android-Portierung (Kotlin) vorgesehen:
│            Models, Audio (AVAudioEngine/Core-Audio-Tap), Queue + HealthChecker,
│            API-Client (profilgesteuert), LiveTranscriber (SpeechAnalyzer), Persistenz
├── UI/     – SwiftUI + AppKit: FloatingButton (NSPanel), LivePopup, Dashboard, Wizard
└── Support – Benachrichtigungen
```

Die Live-Transkription läuft on-device über Apples natives `SpeechAnalyzer`/
`SpeechTranscriber` (macOS 26+). Das Sprachmodell wird beim ersten Start einmalig
**vom System** geladen (kein HuggingFace-Download), danach offline; es wird **keine**
Aufnahme gespeichert und **nichts** in die Cloud gesendet.
