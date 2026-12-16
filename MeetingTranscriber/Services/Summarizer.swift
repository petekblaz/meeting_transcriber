import Foundation

/// Turns a transcript into notes via OpenRouter (OpenAI-compatible chat API).
struct Summarizer {
    var apiKey: String
    var model: String

    struct Input {
        var myName: String
        var language: SummaryLanguage
        var profileName: String
        var instructions: String
        var record: MeetingRecord
    }

    enum Failure: LocalizedError {
        case missingKey, http(Int, String), empty
        var errorDescription: String? {
            switch self {
            case .missingKey: "Add your OpenRouter API key in Settings."
            case let .http(code, body): APIError.describe(status: code, body: body)
            case .empty: "OpenRouter returned an empty summary."
            }
        }
    }

    private struct APIError: Decodable, LocalizedError {
        struct Metadata: Decodable {
            var provider_name: String?
            var raw: String?
        }
        struct Envelope: Decodable { var error: APIError }
        var code: Int?
        var message: String?
        var metadata: Metadata?

        static func describe(status: Int, body: String) -> String {
            let response = try? JSONDecoder().decode(Envelope.self, from: Data(body.utf8))
            return response?.error.description(status: status) ?? fallback(status)
        }

        var errorDescription: String? { description(status: code) }

        private func description(status: Int?) -> String {
            // OpenRouter can wrap a provider's 403 inside a 502, with JSON encoded as a string.
            if let raw = metadata?.raw,
               let upstream = try? JSONDecoder().decode(Envelope.self, from: Data(raw.utf8)).error {
                let provider = metadata?.provider_name ?? "The model provider"
                if upstream.code == 403, upstream.message?.localizedCaseInsensitiveContains("flagged") == true {
                    return Self.flagged(provider: provider)
                }
                let reason = upstream.code.map { " (\($0))" } ?? ""
                return "\(provider) rejected the notes request\(reason). \(Self.detail(upstream.message))"
            }
            if status == 401 { return "OpenRouter rejected the API key (401). Check it in Settings > General." }
            if status == 402 { return "OpenRouter reported insufficient credits (402). Check your balance and key limit." }
            guard let message, !message.isEmpty else { return Self.fallback(status) }
            let reason = status.map { " (\($0))" } ?? ""
            return "OpenRouter\(reason) - \(Self.detail(message))"
        }

        static func flagged(provider: String) -> String {
            "\(provider) reported a flagged account (403 via OpenRouter). Check for an account email or contact OpenRouter support. Once resolved, use Summarize to retry with the saved transcript."
        }

        private static func detail(_ message: String?) -> String {
            guard let message, !message.isEmpty else { return "Check your OpenRouter activity for details." }
            return String(message.prefix(300))
        }

        private static func fallback(_ status: Int?) -> String {
            let reason = status.map { " (\($0))" } ?? ""
            return "OpenRouter could not generate notes\(reason). Check your OpenRouter activity for details."
        }
    }

    /// Older versions saved only the first 300 characters of the response, often mid-JSON.
    static func displayError(_ saved: String) -> String {
        guard saved.hasPrefix("OpenRouter error 502: {") else { return saved }
        if saved.contains("403"), saved.contains("flagged for suspicious activity") {
            return APIError.flagged(provider: "The model provider")
        }
        return APIError.describe(status: 502, body: String(saved.dropFirst("OpenRouter error 502: ".count)))
    }

    struct Output {
        var text: String
        /// Short title written by the model, nil if it didn't give one.
        var title: String?
        /// Real names of the other people in the meeting (not me).
        var participants: [String] = []
        /// Exact cost in USD as reported by OpenRouter.
        var costUSD: Double
        var tokens: Int
    }

    func summarize(_ input: Input) async throws -> Output {
        guard !apiKey.isEmpty else { throw Failure.missingKey }
        let me = input.myName.isEmpty ? "the user" : input.myName
        let record = input.record

        let system = """
        You write meeting notes from an automatic speech transcript for \(me).
        Rules:
        - The transcript comes from speech recognition and may contain mistakes. Fix obvious recognition errors silently.
        \(input.record.speakersMixed == true
            ? "- This transcript was made from one mixed recording, so everyone is labelled \"Speaker N\". One of the speakers is \(me): work out which one from context (being addressed by name, talking about their own work). \"I/me/my\" in the instructions means \(me)."
            : "- Lines labelled \"\(me) (me)\" come from \(me)'s own microphone: they are always \(me). \"I/me/my\" in the instructions means \(me).")
        - Other people are labelled "Speaker 1", "Speaker 2", … Work out their real names from context (people greeting or addressing each other, introductions, the participant list). Use real names when reasonably sure, otherwise keep the label.
        - Without headphones, \(me)'s microphone may also pick up other people. If a "(me)" line repeats what another speaker just said, it is an echo: ignore it.
        - Only use information from the transcript. Don't invent tasks, names or dates.
        - The meeting title may be a call window title such as "Chat | Last, First" (Microsoft Teams). A name in it is usually one of the other people.
        - Write in \(input.language.promptText). Output clean Markdown only (headings, bullet lists, bold). No preamble.
        - Start your answer with exactly these three lines, then the notes:
        Title: <short title about the main topic, at most 8 words>
        Participants: <real names of the other people in the meeting, comma-separated, "First Last" order, without \(me); leave empty if unknown>
        ---
        """

        var details = [
            "Meeting: \(record.title)",
            "Type: \(input.profileName)",
            "App: \(record.context.app.displayName)",
            "Date: \(record.startedAt.formatted(date: .complete, time: .shortened))",
            "Duration: \(record.duration.durationString)",
        ]
        // After the first summary the title is the AI one, so keep passing the window title for names.
        if let window = record.context.windowTitle, !window.isEmpty, window != record.title {
            details.append("Call window title: \(window)")
        }
        if !record.context.participants.isEmpty {
            details.append("Invited participants (from calendar): \(record.context.participants.joined(separator: ", "))")
        }

        let user = """
        \(details.joined(separator: "\n"))

        What I need from this meeting:
        \(input.instructions)

        Transcript:
        \(record.segments.formatted(myName: input.myName))
        """

        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Meeting Transcriber", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0.2,
            "usage": ["include": true],
        ] as [String: Any])

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try Self.decodeResponse(data, status: status, myName: input.myName)
    }

    static func decodeResponse(_ data: Data, status: Int, myName: String) throws -> Output {
        guard status == 200 else { throw Failure.http(status, String(decoding: data, as: UTF8.self)) }

        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String? }
                var message: Message?
                var error: APIError?
            }
            struct Usage: Decodable {
                var cost: Double?
                var total_tokens: Int?
            }
            var choices: [Choice]?
            var error: APIError?
            var usage: Usage?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        // A generation can fail after HTTP 200, even alongside partial content.
        let choice = decoded.choices?.first
        if let error = decoded.error ?? choice?.error { throw error }
        let content = choice?.message?.content ?? ""
        let parsed = Self.parse(content, myName: myName)
        guard !parsed.notes.isEmpty else { throw Failure.empty }
        return Output(text: parsed.notes, title: parsed.title, participants: parsed.participants,
                      costUSD: decoded.usage?.cost ?? 0, tokens: decoded.usage?.total_tokens ?? 0)
    }

    /// Splits the "Title: / Participants: / ---" header off the answer.
    /// Without a header the whole answer is the notes.
    static func parse(_ content: String, myName: String) -> (title: String?, participants: [String], notes: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: "\n")
        guard let separator = lines.prefix(8).firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return (nil, [], trimmed) }

        var title: String?
        var participants: [String]?
        for line in lines[..<separator] {
            // Models sometimes bold the labels ("**Title:**").
            let clean = line.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespaces)
            if let value = clean.value(after: "title:") {
                title = value.isEmpty ? nil : value
            } else if let value = clean.value(after: "participants:") {
                let ignored: Set<String> = ["", "none", "unknown", "n/a", myName.lowercased()]
                participants = value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !ignored.contains($0.lowercased()) && !$0.lowercased().hasPrefix("speaker ") }
            }
        }
        guard title != nil || participants != nil else { return (nil, [], trimmed) }
        let notes = lines[(separator + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, participants ?? [], notes)
    }
}

private extension String {
    /// "Title: Foo" -> "Foo" when the line starts with `label` (case-insensitive).
    func value(after label: String) -> String? {
        guard lowercased().hasPrefix(label) else { return nil }
        return String(dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
    }
}
