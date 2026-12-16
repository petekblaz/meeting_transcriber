import Foundation

/// The MCP tools. Each call reads the meeting folders fresh from disk, so new meetings and the
/// live transcript (saved by the app every few seconds while recording) are always current.
@MainActor
enum MeetingTools {
    struct ToolError: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static var instructions: String {
        let me = Library.myName.isEmpty ? "Me" : "\(Library.myName) (me)"
        return """
        Meeting Transcriber: recorded calls (Zoom, Teams, Meet…) with AI notes and full transcripts.
        - get_live_meeting: the call being recorded right now. Poll it with `since` to get only new lines.
        - list_meetings: find past meetings by date, person or title.
        - search_meetings: find what was said about a topic, across all transcripts and notes.
        - get_meeting: read one meeting's notes and/or transcript.
        In transcripts "\(me)" is the user, from their own microphone. "Speaker 1", "Speaker 2"… are the
        other people; the numbers reset in every meeting, and the notes usually name them.
        The text comes from speech recognition: expect misheard words.
        """
    }

    static let names: Set<String> = ["list_meetings", "search_meetings", "get_meeting", "get_live_meeting"]

    static let definitions: [[String: Any]] = [
        [
            "name": "list_meetings",
            "description": "List recorded meetings, newest first, with id, date, length, title, people and whether notes exist. Filter by date range, person or title.",
            "inputSchema": schema([
                "from": dateProperty("First day to include"),
                "to": dateProperty("Last day to include"),
                "person": ["type": "string", "description": "Part of a person's name (matches people, title and call window title; case and accents ignored)."],
                "title": ["type": "string", "description": "Part of the meeting title."],
                "limit": ["type": "integer", "description": "Max meetings to return (default 50)."],
            ]),
            "annotations": ["readOnlyHint": true, "title": "List meetings"],
        ],
        [
            "name": "search_meetings",
            "description": "Search all transcripts and notes for words. Returns matching meetings with the best transcript lines (timestamped) and note lines. Case and accents are ignored; words match inside longer words, so use word stems for inflected languages (e.g. 'pogodb' finds pogodba/pogodbe).",
            "inputSchema": schema([
                "query": ["type": "string", "description": "Words to find. Meetings with all words rank first."],
                "from": dateProperty("First day to include"),
                "to": dateProperty("Last day to include"),
                "person": ["type": "string", "description": "Only meetings with this person."],
                "limit": ["type": "integer", "description": "Max meetings to return (default 10)."],
            ], required: ["query"]),
            "annotations": ["readOnlyHint": true, "title": "Search meetings"],
        ],
        [
            "name": "get_meeting",
            "description": "Read one meeting: header (date, people, app), the AI notes and/or the full transcript. Transcripts can be long: use `from`/`to` to read only part of it.",
            "inputSchema": schema([
                "id": ["type": "string", "description": "Meeting id (or folder name) from list_meetings or search_meetings."],
                "part": ["type": "string", "enum": ["notes", "transcript", "all"], "description": "What to return (default notes)."],
                "from": ["type": "string", "description": "Transcript start, as mm:ss or h:mm:ss."],
                "to": ["type": "string", "description": "Transcript end, as mm:ss or h:mm:ss."],
            ], required: ["id"]),
            "annotations": ["readOnlyHint": true, "title": "Get meeting"],
        ],
        [
            "name": "get_live_meeting",
            "description": "The meeting being recorded right now, with its transcript so far (updated about every 5 seconds). Pass `since` to get only lines from that time on; the answer tells you what to pass next time.",
            "inputSchema": schema([
                "since": ["type": "string", "description": "Only lines starting at or after this time in the meeting, as mm:ss or h:mm:ss."],
            ]),
            "annotations": ["readOnlyHint": true, "title": "Get live meeting"],
        ],
    ]

    static func call(_ name: String, _ args: [String: Any]) throws -> String {
        let library = Library()
        switch name {
        case "list_meetings": return try list(library, args)
        case "search_meetings": return try search(library, args)
        case "get_meeting": return try meeting(library, args)
        case "get_live_meeting": return try live(library, args)
        default: throw ToolError("Unknown tool: \(name)")
        }
    }

    // MARK: Tools

    private static func list(_ library: Library, _ args: [String: Any]) throws -> String {
        var meetings = try library.filtered(args)
        if let title = args.string("title") {
            meetings = meetings.filter { $0.title.folded.contains(title.folded) }
        }
        let limit = max(1, args.int("limit") ?? 50)
        guard !meetings.isEmpty else { return "No meetings match." }
        var lines = ["\(meetings.count) meeting(s), newest first\(meetings.count > limit ? ", showing \(limit)" : ""). Times are local (\(TimeZone.current.identifier))."]
        lines += meetings.prefix(limit).map { library.oneLine($0) }
        return lines.joined(separator: "\n")
    }

    private static func search(_ library: Library, _ args: [String: Any]) throws -> String {
        guard let query = args.string("query") else { throw ToolError("`query` is required.") }
        let phrase = query.folded
        var terms: [String] = []
        for term in phrase.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) where !terms.contains(term) {
            terms.append(term)
        }
        guard !terms.isEmpty else { throw ToolError("`query` is empty.") }

        struct Hit { var record: MeetingRecord; var found: Set<String>; var lines: [(score: Int, segment: TranscriptSegment)]; var noteLines: [String] }
        var hits: [Hit] = []
        for record in try library.filtered(args) {
            var found = Set(terms.filter { record.title.folded.contains($0) })
            var lines: [(Int, TranscriptSegment)] = []
            for segment in record.segments {
                let text = segment.text.folded
                let matched = terms.filter { text.contains($0) }
                guard !matched.isEmpty else { continue }
                found.formUnion(matched)
                lines.append((matched.count + (terms.count > 1 && text.contains(phrase) ? terms.count : 0), segment))
            }
            var noteLines: [String] = []
            for line in (record.summary ?? "").split(separator: "\n") {
                let matched = terms.filter { line.folded.contains($0) }
                guard !matched.isEmpty else { continue }
                found.formUnion(matched)
                noteLines.append(String(line).trimmingCharacters(in: .whitespaces))
            }
            if !found.isEmpty { hits.append(Hit(record: record, found: found, lines: lines, noteLines: noteLines)) }
        }
        guard !hits.isEmpty else { return "Nothing found for \"\(query)\"." }
        hits.sort {
            if $0.found.count != $1.found.count { return $0.found.count > $1.found.count }
            let a = $0.lines.count + $0.noteLines.count, b = $1.lines.count + $1.noteLines.count
            return a != b ? a > b : $0.record.startedAt > $1.record.startedAt
        }

        let limit = max(1, args.int("limit") ?? 10)
        var out = ["\(hits.count) meeting(s) match \"\(query)\"\(hits.count > limit ? ", showing \(limit)" : ""). Read more with get_meeting (id, from/to)."]
        for hit in hits.prefix(limit) {
            out.append("")
            out.append(library.oneLine(hit.record))
            if terms.count > 1 { out.append("  found \(hit.found.count)/\(terms.count) words") }
            for line in hit.noteLines.prefix(3) {
                out.append("  notes: \(line.excerpt(around: terms, length: 300))")
            }
            let best = hit.lines.sorted { $0.score > $1.score }.prefix(4).map(\.segment).sorted { $0.startMs < $1.startMs }
            for segment in best {
                out.append("  [\(segment.startMs.timestampString)] \(segment.speakerName(myName: library.myName)): \(segment.text.excerpt(around: terms, length: 300))")
            }
            if hit.lines.count > best.count { out.append("  … \(hit.lines.count - best.count) more matching transcript line(s)") }
        }
        return out.joined(separator: "\n")
    }

    private static func meeting(_ library: Library, _ args: [String: Any]) throws -> String {
        guard let id = args.string("id") else { throw ToolError("`id` is required.") }
        guard let record = library.find(id) else { throw ToolError("No meeting with id \"\(id)\". Use list_meetings to find it.") }
        let part = args.string("part") ?? "notes"
        var out = [library.header(record)]

        if part == "notes" || part == "all" {
            out.append("## Notes\n\n" + (record.summary ?? "No notes yet\(record.summaryError.map { " (\($0))" } ?? ""). Ask for part \"transcript\"."))
        }
        if part == "transcript" || part == "all" {
            let fromMs = try args.timestamp("from") ?? 0
            let toMs = try args.timestamp("to") ?? .max
            let segments = record.segments.filter { $0.endMs >= fromMs && $0.startMs <= toMs }
            var section = "## Transcript"
            if record.speakersMixed == true {
                section += "\n\n(Transcribed from the mixed recording: the user's lines are not separated from the others.)"
            }
            section += "\n\n" + (segments.isEmpty ? "No transcript lines in this range." : segments.formatted(myName: library.myName))
            out.append(section)
        }
        return out.joined(separator: "\n\n")
    }

    private static func live(_ library: Library, _ args: [String: Any]) throws -> String {
        guard let record = library.live else {
            var text = "No meeting is being recorded right now."
            if let last = library.meetings.first(where: { $0.endedAt != nil }) {
                text += " The most recent one:\n" + library.oneLine(last)
            }
            return text
        }
        let sinceMs = try args.timestamp("since") ?? 0
        let segments = record.segments.filter { $0.startMs >= sinceMs }
        var out = [library.header(record)]
        out.append(segments.isEmpty
            ? "No new transcript lines\(sinceMs > 0 ? " since \(sinceMs.timestampString)" : " yet")."
            : "## Transcript\(sinceMs > 0 ? " from \(sinceMs.timestampString)" : "")\n\n" + segments.formatted(myName: library.myName))
        if let last = record.segments.last {
            out.append("To get new lines next time, call get_live_meeting with since = \"\(last.startMs.timestampString)\" (that last line is repeated, because it may still be growing).")
        }
        return out.joined(separator: "\n\n")
    }

    // MARK: Schema helpers

    private static func schema(_ properties: [String: Any], required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required]
    }

    private static func dateProperty(_ text: String) -> [String: Any] {
        ["type": "string", "description": "\(text), as YYYY-MM-DD (local time)."]
    }
}

// MARK: - Library

/// The meetings on disk, read the same way the app reads them.
@MainActor
private struct Library {
    let root: URL
    let meetings: [MeetingRecord]
    let myName = Library.myName

    static var myName: String {
        UserDefaults.standard.string(forKey: "myName") ?? NSFullUserName().components(separatedBy: " ").first ?? ""
    }

    init() {
        let path = UserDefaults.standard.string(forKey: "outputFolderPath")
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Meeting Transcriber").path
        root = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        meetings = MeetingStore.loadRecords(in: root)
    }

    var live: MeetingRecord? { meetings.first { status($0) == .live } }

    func find(_ id: String) -> MeetingRecord? {
        meetings.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame || $0.folderName == id }
    }

    enum Status: String { case finished, live, unfinished }

    /// Live = no end time and saved within the last few save intervals. No end time but stale = the app quit mid-recording.
    func status(_ record: MeetingRecord) -> Status {
        guard record.endedAt == nil else { return .finished }
        let file = root.appendingPathComponent(record.folderName).appendingPathComponent("meeting.json")
        let saved = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return Date().timeIntervalSince(saved) < MeetingStore.liveSaveInterval * 6 ? .live : .unfinished
    }

    /// Applies the shared `from`, `to` and `person` filters.
    func filtered(_ args: [String: Any]) throws -> [MeetingRecord] {
        var result = meetings
        if let from = try args.day("from") { result = result.filter { $0.startedAt >= from } }
        if let to = try args.day("to"), let end = Calendar.current.date(byAdding: .day, value: 1, to: to) {
            result = result.filter { $0.startedAt < end }
        }
        if let person = args.string("person")?.folded {
            result = result.filter { record in
                (record.people + record.context.participants + [record.title, record.context.windowTitle ?? "", record.context.calendarTitle ?? ""])
                    .contains { $0.folded.contains(person) }
            }
        }
        return result
    }

    func oneLine(_ record: MeetingRecord) -> String {
        var parts = ["id: \(record.id.uuidString)", Self.dateTime.string(from: record.startedAt)]
        switch status(record) {
        case .finished: parts.append(record.duration.durationString)
        case .live: parts.append("LIVE now, \(record.duration.durationString) so far")
        case .unfinished: parts.append("unfinished recording")
        }
        parts.append("\"\(record.title)\"")
        if !record.people.isEmpty { parts.append("with: \(record.people.joined(separator: ", "))") }
        parts.append("profile: \(record.profileName)")
        parts.append(record.summary == nil ? "no notes" : "notes")
        return "- " + parts.joined(separator: " | ")
    }

    func header(_ record: MeetingRecord) -> String {
        var lines = ["# \(record.title)", "id: \(record.id.uuidString)"]
        var when = Self.dateTime.string(from: record.startedAt)
        if let end = record.endedAt { when += "–\(Self.time.string(from: end)) (\(record.duration.durationString))" }
        lines.append("When: \(when), times local (\(TimeZone.current.identifier))")
        lines.append("Status: \(status(record).rawValue) · App: \(record.context.app.displayName) · Profile: \(record.profileName)")
        if !record.people.isEmpty { lines.append("People: \(record.people.joined(separator: ", "))") }
        if let title = record.context.calendarTitle, !title.isEmpty { lines.append("Calendar event: \(title)") }
        if let title = record.context.windowTitle, !title.isEmpty, title != record.title { lines.append("Call window: \(title)") }
        lines.append("Folder: \(root.appendingPathComponent(record.folderName).path)")
        return lines.joined(separator: "\n")
    }

    private static let dateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
}

// MARK: - Helpers

private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        guard let value = self[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func int(_ key: String) -> Int? {
        (self[key] as? NSNumber)?.intValue ?? string(key).flatMap { Int($0) }
    }

    /// "YYYY-MM-DD" → start of that day, local time.
    func day(_ key: String) throws -> Date? {
        guard let text = string(key) else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        guard let date = f.date(from: text) else { throw MeetingTools.ToolError("`\(key)` must be YYYY-MM-DD, got \"\(text)\".") }
        return Calendar.current.startOfDay(for: date)
    }

    /// "mm:ss", "h:mm:ss" or plain seconds → milliseconds.
    func timestamp(_ key: String) throws -> Int? {
        if let number = self[key] as? NSNumber { return Int(number.doubleValue * 1000) }
        guard let text = string(key) else { return nil }
        let parts = text.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil }) else {
            throw MeetingTools.ToolError("`\(key)` must be mm:ss or h:mm:ss, got \"\(text)\".")
        }
        let seconds = parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
        return Int(seconds * 1000)
    }
}

private extension StringProtocol {
    /// Lowercased without accents, for matching ("Čas" → "cas").
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}

private extension String {
    /// About `length` characters around the first matching term, with "…" where text was cut.
    func excerpt(around terms: [String], length: Int) -> String {
        let text = trimmingCharacters(in: .whitespaces)
        guard text.count > length else { return text }
        let folded = text.folded
        let chars = Array(text)
        var hit = 0
        if let range = terms.lazy.compactMap({ folded.range(of: $0) }).first {
            hit = folded.distance(from: folded.startIndex, to: range.lowerBound)
        }
        // Folding can change the length slightly (e.g. "ß" → "ss"); clamp to the original.
        let start = Swift.max(0, Swift.min(hit - length / 3, chars.count - length))
        let end = Swift.min(chars.count, start + length)
        return (start > 0 ? "…" : "") + String(chars[start..<end]) + (end < chars.count ? "…" : "")
    }
}
