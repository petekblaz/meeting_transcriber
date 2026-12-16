import Foundation

/// Transcribes a saved audio file with the Soniox async (file) API.
/// Used when the live stream failed (e.g. no internet during the call).
/// Docs: https://soniox.com/docs/stt/async/async-transcription
struct SonioxFileTranscriber {
    var apiKey: String
    var languageHints: [String]
    var terms: [String] = []
    var model = "stt-async-v5"

    /// Soniox async: $0.10 per hour of audio (soniox.com/pricing, Oct 2026).
    static let usdPerHour = 0.10

    enum Failure: LocalizedError {
        case http(String, Int, String), failed(String), timedOut
        var errorDescription: String? {
            switch self {
            case let .http(step, code, body): "Soniox \(step) failed (\(code)): \(body.prefix(200))"
            case let .failed(message): "Soniox transcription failed: \(message)"
            case .timedOut: "Soniox transcription took too long."
            }
        }
    }

    private static let base = URL(string: "https://api.soniox.com/v1/")!

    func transcribe(fileURL: URL, diarization: Bool,
                    onStatus: @escaping @Sendable (String) -> Void = { _ in }) async throws -> [SonioxSession.Token] {
        onStatus("Uploading…")
        let fileID = try await upload(fileURL)
        defer { Task { try? await delete("files/\(fileID)") } }

        onStatus("Transcribing…")
        var body: [String: Any] = [
            "model": model,
            "file_id": fileID,
            "language_hints": languageHints,
            "enable_language_identification": true,
            "enable_speaker_diarization": diarization,
        ]
        let terms = terms.filter { !$0.isEmpty }
        if !terms.isEmpty { body["context"] = ["terms": terms] }
        let created = try await json("transcriptions", method: "POST", body: body, step: "create transcription")
        guard let transcriptionID = created["id"] as? String else { throw Failure.failed("no transcription id") }
        defer { Task { try? await delete("transcriptions/\(transcriptionID)") } }

        // Roughly 1 min of processing per hour of audio; give it plenty of time.
        for _ in 0..<900 {
            let status = try await json("transcriptions/\(transcriptionID)", step: "check status")
            switch status["status"] as? String {
            case "completed":
                let transcript = try await json("transcriptions/\(transcriptionID)/transcript", step: "download transcript")
                return (transcript["tokens"] as? [[String: Any]] ?? []).compactMap { t in
                    guard let text = t["text"] as? String else { return nil }
                    return SonioxSession.Token(text: text,
                                               startMs: t["start_ms"] as? Int ?? 0,
                                               endMs: t["end_ms"] as? Int ?? 0,
                                               isFinal: true,
                                               speaker: t["speaker"] as? String,
                                               language: t["language"] as? String)
                }
            case "error":
                throw Failure.failed(status["error_message"] as? String ?? "unknown error")
            default:
                try await Task.sleep(for: .seconds(2))
            }
        }
        throw Failure.timedOut
    }

    // MARK: HTTP

    private func upload(_ fileURL: URL) async throws -> String {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: Self.base.appendingPathComponent("files"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(try Data(contentsOf: fileURL))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 201 || code == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String else {
            throw Failure.http("upload", code, String(decoding: data, as: UTF8.self))
        }
        return id
    }

    private func json(_ path: String, method: String = "GET", body: [String: Any]? = nil, step: String) async throws -> [String: Any] {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.http(step, code, String(decoding: data, as: UTF8.self))
        }
        return object
    }

    private func delete(_ path: String) async throws {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        _ = try await URLSession.shared.data(for: request)
    }
}
