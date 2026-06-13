# Local Voice Capture

Native macOS-App (SwiftUI + AppKit) zum Aufnehmen, lokalen Speichern und Transkribieren
von Audio über einen **selbst gehosteten, diarisierungsfähigen Whisper-Dienst** – plus
**Live-Transkription on-device** (WhisperKit/CoreML).

- **Zielplattform:** macOS 15+, Apple Silicon only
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
| Systemaudio | Bildschirm- & Systemaudio-Aufnahme (TCC, via ScreenCaptureKit) | beim ersten Start einer Systemaudio-Aufnahme |
| Mikrofon + Systemaudio (gemischt) | **beide** der obigen | beim ersten Start einer gemischten Aufnahme |
| Benachrichtigungen | Mitteilungen | beim App-Start |

Wird eine Berechtigung verweigert, zeigt die App einen Hinweis mit dem passenden Pfad
in den Systemeinstellungen; die Queue verliert dabei nichts.

### Audioquellen

Im Wizard und in den Einstellungen wählbar:

- **Mikrofon** – nur die eigene Stimme / Raumton.
- **Systemaudio** – nur der System-Sound (z. B. Remote-Teilnehmer eines Online-Meetings über Lautsprecher/Kopfhörer).
- **Mikrofon + Systemaudio (gemischt)** – beide Quellen werden synchron erfasst und in *eine* WAV-Datei gemischt. Das ist der wichtige Modus für Meeting-Mitschnitte (Teams/Zoom): nur so sind sowohl der Nutzer selbst als auch alle Remote-Teilnehmer in der Aufnahme – Voraussetzung dafür, dass die anschließende Sprecherdiarisierung alle Stimmen trennen kann.

Technisch: Mikrofon via `AVAudioEngine`, Systemaudio via `ScreenCaptureKit`. Im gemischten Modus
laufen beide Streams in einen gemeinsamen `AVAudioEngine`-Mixer-Graphen; das Systemaudio wird über
einen `AVAudioPlayerNode` eingespeist, sodass die Engine beide Clock-Domains automatisch
zusammenführt. Der Mixer-Ausgang wird abgegriffen und ins Zielformat geschrieben; die
Lautsprecher-Ausgabe ist stummgeschaltet (kein Feedback). Ergebnis ist – wie bei den Einzelquellen –
eine WAV-Datei mit 16 kHz/mono/16-bit.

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
│            Models, Audio (AVAudioEngine/ScreenCaptureKit), Queue + HealthChecker,
│            API-Client (profilgesteuert), LiveTranscriber (WhisperKit), Persistenz
├── UI/     – SwiftUI + AppKit: FloatingButton (NSPanel), LivePopup, Dashboard, Wizard
└── Support – Benachrichtigungen
```

Die Live-Transkription lädt ihr WhisperKit-Modell beim ersten Start des Live-Modus
herunter (Hugging Face, danach lokal gecacht) und speichert **keine** Aufnahme.
