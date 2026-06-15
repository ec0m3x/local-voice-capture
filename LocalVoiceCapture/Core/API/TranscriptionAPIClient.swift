import Foundation

/// HTTP-Client für den Transkriptions-Dienst. Profilgesteuert (Diarization / OpenAI-
/// Fallback); kennt drei Operationen: Health-Check, Modell-Listing, Transkription.
/// Bewusst nur Foundation/URLSession – keine UI-Abhängigkeit (Android-Portierung:
/// gleiche Schnittstelle mit OkHttp).
final class TranscriptionAPIClient: Sendable {

    enum APIError: LocalizedError {
        case invalidEndpoint
        case httpError(Int, String)
        case unreachable(String)

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                return "Die Endpoint-URL ist ungültig."
            case .httpError(let code, let body):
                return "Dienst antwortete mit HTTP \(code): \(body.prefix(200))"
            case .unreachable(let message):
                return "Dienst nicht erreichbar: \(message)"
            }
        }
    }

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            // Per-Request-Timeout: deckt den kompletten Roundtrip ab (Upload großer
            // WAV + GPU-Transkription large-v3 + Diarization). Der vorherige Wert
            // (30s) schlug schon bei mittelgroßen Dateien fehl, sobald der Server
            // länger für die Transkription brauchte.
            config.timeoutIntervalForRequest = 600
            // Hartes Maximum für eine Ressource. 2h reicht für sehr lange Meetings;
            // darüber ist etwas anderes kaputt (Server hängt, Netz weg).
            config.timeoutIntervalForResource = 60 * 60 * 2
            self.session = URLSession(configuration: config)
        }
    }

    /// Setzt `Authorization: Bearer <key>`, wenn ein API-Key konfiguriert ist.
    /// Der WhisperX-Dienst antwortet sonst auf `/v1/audio/transcriptions` mit 403.
    private func authorize(_ request: inout URLRequest, apiKey: String) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    }

    private func baseURL(_ endpoint: String) throws -> URL {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed),
              url.scheme?.hasPrefix("http") == true
        else { throw APIError.invalidEndpoint }
        return url
    }

    // MARK: - Health-Check

    /// Prüft, ob der Dienst erreichbar ist. Reihenfolge: dedizierter Health-Pfad →
    /// Modell-Listing → Basis-URL ("antwortet überhaupt mit HTTP").
    func isHealthy(endpoint: String, apiKey: String = "", profile kind: BackendProfileKind) async -> Bool {
        let profile = BackendProfile.profile(for: kind)
        guard let base = try? baseURL(endpoint) else { return false }

        var candidates: [String] = []
        if let health = profile.healthPath { candidates.append(health) }
        if let models = profile.modelsPath { candidates.append(models) }
        candidates.append("")

        for path in candidates {
            let url = path.isEmpty ? base : base.appendingPathComponent(path)
            var request = URLRequest(url: url)
            authorize(&request, apiKey: apiKey)
            request.timeoutInterval = 5
            if let (_, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200..<500).contains(http.statusCode) {
                // Auch 404 auf einem Hilfspfad heißt: der Server lebt.
                return true
            }
        }
        return false
    }

    // MARK: - Modell-Listing

    /// Holt die auf dem Dienst verfügbaren Modelle. Versteht sowohl das OpenAI-Format
    /// ({ data: [{id}] }) als auch eine schlichte Liste ({ models: [...] } / ["a","b"]).
    /// Wirft, wenn der Dienst kein Listing anbietet → Wizard fällt auf manuelle Eingabe zurück.
    func listModels(endpoint: String, apiKey: String = "", profile kind: BackendProfileKind) async throws -> [String] {
        let profile = BackendProfile.profile(for: kind)
        guard let modelsPath = profile.modelsPath else { return [] }
        let url = try baseURL(endpoint).appendingPathComponent(modelsPath)
        var request = URLRequest(url: url)
        authorize(&request, apiKey: apiKey)
        request.timeoutInterval = 10

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        return Self.parseModelList(data)
    }

    static func parseModelList(_ data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        // OpenAI: { "data": [{ "id": "..." }] }
        if let dict = json as? [String: Any] {
            if let list = dict["data"] as? [[String: Any]] {
                return list.compactMap { $0["id"] as? String }
            }
            // Schlicht: { "models": ["large-v3", ...] } oder { "models": [{ "name": ... }] }
            if let names = dict["models"] as? [String] { return names }
            if let list = dict["models"] as? [[String: Any]] {
                return list.compactMap { ($0["name"] ?? $0["id"]) as? String }
            }
        }
        if let names = json as? [String] { return names }
        return []
    }

    // MARK: - Transkription

    /// Lädt eine WAV-Datei per multipart/form-data hoch und mappt die Response über
    /// den `TranscriptionResponseMapper` auf das interne Segment-Modell.
    ///
    /// Streaming-Upload: Der Multipart-Body wird in eine temporäre Datei geschrieben,
    /// wobei die WAV-Datei in 1-MB-Chunks ausgelesen und in die Body-Datei appendiert
    /// wird. Damit liegt zu keinem Zeitpunkt ein vollständiges Duplikat der WAV im RAM
    /// – bei einer 500-MB-Datei werden nur ~1 MB zusätzlich gehalten. Anschließend wird
    /// `uploadTask(with:fromFile:)` benutzt, das die Datei intern gestreamt an den
    /// Server sendet.
    func transcribe(
        fileURL: URL,
        endpoint: String,
        apiKey: String = "",
        profile kind: BackendProfileKind,
        model: String,
        language: String
    ) async throws -> TranscriptionResult {
        let profile = BackendProfile.profile(for: kind)
        let url = try baseURL(endpoint).appendingPathComponent(profile.transcribePath)

        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        authorize(&request, apiKey: apiKey)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var fields = profile.extraFormFields
        fields["model"] = model
        fields["language"] = language

        let bodyURL = try writeMultipartBody(
            boundary: boundary,
            fields: fields,
            fileFieldName: "file",
            fileURL: fileURL,
            fileMimeType: "audio/wav"
        )

        defer { try? FileManager.default.removeItem(at: bodyURL) }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.upload(for: request, fromFile: bodyURL)
        } catch {
            throw APIError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw APIError.httpError(code, String(data: data, encoding: .utf8) ?? "")
        }
        return try TranscriptionResponseMapper.map(data: data, profile: kind)
    }

    /// Schreibt einen multipart/form-data-Body in eine temporäre Datei.
    /// Header + Trailer liegen komplett im RAM (einige hundert Byte). Der Datei-Anteil
    /// wird in 1-MB-Chunks per `FileHandle` durchgereicht, damit auch bei mehreren
    /// hundert MB großen WAVs der Speicherverbrauch konstant bleibt.
    private func writeMultipartBody(
        boundary: String,
        fields: [String: String],
        fileFieldName: String,
        fileURL: URL,
        fileMimeType: String
    ) throws -> URL {
        // Temporäre Datei anlegen. Nicht in FileManager.default.temporaryDirectory,
        // weil das im App-Sandbox-Container liegt und mit dem Profil korrekt aufgeräumt
        // wird, sobald wir sie wieder löschen.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lvc-uploads", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let bodyURL = tempDir.appendingPathComponent("upload-\(UUID().uuidString).bin")
        FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: bodyURL) else {
            throw APIError.unreachable("Temporäre Upload-Datei konnte nicht angelegt werden.")
        }
        defer { try? handle.close() }

        // Header: alle Formularfelder + Eröffnung des File-Teils.
        // Dictionary-Iteration ist nicht stabil; explizit nach Key sortieren, damit
        // der Body reproduzierbar gleich aussieht.
        var header = Data()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            header.append("--\(boundary)\r\n")
            header.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            header.append("\(value)\r\n")
        }
        header.append("--\(boundary)\r\n")
        header.append("Content-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(fileURL.lastPathComponent)\"\r\n")
        header.append("Content-Type: \(fileMimeType)\r\n\r\n")
        try handle.write(contentsOf: header)

        // Audio-Anteil: in 1-MB-Chunks durchreichen.
        guard let fileHandle = try? FileHandle(forReadingFrom: fileURL) else {
            throw APIError.unreachable("Audiodatei konnte nicht gelesen werden: \(fileURL.path)")
        }
        defer { try? fileHandle.close() }

        let chunkSize = 1024 * 1024
        while autoreleasepool(invoking: {
            let chunk = fileHandle.readData(ofLength: chunkSize)
            if chunk.isEmpty { return false }
            try? handle.write(contentsOf: chunk)
            return true
        }) {}

        // Trailer: schließende Boundary.
        var trailer = Data()
        trailer.append("\r\n--\(boundary)--\r\n")
        try handle.write(contentsOf: trailer)

        return bodyURL
    }
}

private extension Data {
    mutating func append(_ string: String) {
        if let data = string.data(using: .utf8) {
            append(data)
        }
    }
}
