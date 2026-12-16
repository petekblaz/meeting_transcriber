import Foundation

/// How a profile reacts when a matching call is detected.
enum StartMode: String, Codable, CaseIterable, Identifiable {
    case ask      // show a notification, user clicks "Record"
    case auto     // start recording immediately
    case never    // ignore matching calls

    var id: String { rawValue }
    var label: String {
        switch self {
        case .ask: "Ask me"
        case .auto: "Record automatically"
        case .never: "Don't record"
        }
    }
}

/// A meeting type with its own matching rules and summary instructions,
/// e.g. "Daily standup" (Zoom, only my tasks) or "Client call" (Teams, full notes).
struct Profile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Apps this profile applies to. Empty means any app.
    var apps: Set<MeetingApp> = []
    /// Matched (case-insensitive) against the calendar event title and the call window title.
    var titleKeywords: [String] = []
    /// Matched against calendar attendee names/emails and the call window title.
    var participantKeywords: [String] = []
    /// Zoom meeting IDs (digits) or Teams meeting link fragments, matched against calendar links.
    var meetingIDs: [String] = []
    var startMode: StartMode = .ask
    /// What the summary should contain. Sent to the LLM as-is.
    var instructions: String
    /// Names, project names and jargon that help Soniox spell things right.
    var vocabulary: [String] = []
    var saveAudio = true

    /// Only match calls that start inside this time window (optional).
    var timeWindow: TimeWindow?

    /// True when every rule this profile has matches the call.
    /// Profiles are checked top to bottom; the first match wins.
    func matches(_ context: MeetingContext, at date: Date = Date()) -> Bool {
        if !apps.isEmpty && !apps.contains(context.app) { return false }
        if let timeWindow, !timeWindow.contains(date) { return false }

        // Meeting ID / title / participant rules: if any are set, at least one must match.
        let hasSpecificRules = !meetingIDs.isEmpty || !titleKeywords.isEmpty || !participantKeywords.isEmpty
        guard hasSpecificRules else { return true }

        let ids = context.meetingIDs.map { $0.lowercased() }
        let idMatch = meetingIDs.contains { id in
            let needle = id.lowercased().filter { !$0.isWhitespace }
            return !needle.isEmpty && ids.contains { $0.contains(needle) }
        }
        let titles = [context.calendarTitle, context.windowTitle].compactMap { $0?.lowercased() }
        let titleMatch = titleKeywords.contains { kw in
            let k = kw.lowercased().trimmingCharacters(in: .whitespaces)
            return !k.isEmpty && titles.contains { $0.contains(k) }
        }
        let people = (context.participants + [context.windowTitle ?? ""]).map { $0.lowercased() }
        let participantMatch = participantKeywords.contains { kw in
            let k = kw.lowercased().trimmingCharacters(in: .whitespaces)
            return !k.isEmpty && people.contains { $0.contains(k) }
        }
        return idMatch || titleMatch || participantMatch
    }

    /// Short description of the rules, for the profile list.
    var rulesSummary: String {
        var parts = [apps.isEmpty ? "Any app" : apps.map(\.displayName).sorted().joined(separator: ", ")]
        if let timeWindow { parts.append(timeWindow.summary) }
        if !meetingIDs.isEmpty || !titleKeywords.isEmpty || !participantKeywords.isEmpty { parts.append("specific meetings") }
        return parts.joined(separator: " · ")
    }
}

/// Days + time of day when a profile applies, e.g. Mon–Fri 9:00–10:00.
struct TimeWindow: Codable, Hashable {
    /// Minutes after midnight.
    var start = 9 * 60
    var end = 10 * 60
    /// Calendar weekdays: 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, weekdays.contains(weekday) else { return false }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        // Supports windows over midnight, e.g. 22:00–01:00.
        return start <= end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }

    var summary: String {
        "\(Self.daysSummary(weekdays)) \(Self.format(start))–\(Self.format(end))"
    }

    static func format(_ minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// Mon … Sun, in that order, with the calendar's weekday numbers.
    static let orderedDays: [(weekday: Int, short: String)] = [
        (2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat"), (1, "Sun"),
    ]

    static func daysSummary(_ days: Set<Int>) -> String {
        if days == [2, 3, 4, 5, 6] { return "Mon–Fri" }
        if days.count == 7 { return "Every day" }
        return orderedDays.filter { days.contains($0.weekday) }.map(\.short).joined(separator: ", ")
    }
}

extension Profile {
    static let defaults: [Profile] = [
        Profile(
            name: "Daily standup",
            apps: [.zoom],
            startMode: .ask,
            instructions: """
            This is our daily stand-up. Each person says what they will work on today.
            Focus on ME first:
            ## My plan today
            - Grouped by project: what I will do, with any details or deadlines mentioned.
            ## Questions & blockers
            - Questions asked to me or by me, blockers, things someone promised to send me or do for me.
            ## Others
            - One short bullet list per other person: their plan for today (1–3 bullets each).
            """
        ),
        Profile(
            name: "Client call",
            apps: [.teams],
            startMode: .ask,
            instructions: """
            This is a call with a client about their project.
            ## Summary
            - 3–5 bullets with the most important points.
            ## New features & changes requested
            - Each feature: what exactly they want, why, priority/deadline if mentioned.
            ## Decisions
            ## Open questions
            ## Action items
            - Owner + task. Mark my tasks with **(me)**.
            """
        ),
        Profile(
            name: "Other call",
            apps: [],
            startMode: .ask,
            instructions: """
            ## Summary
            - Short bullet summary of the conversation.
            ## Action items
            - Owner + task. Mark my tasks with **(me)**.
            """
        ),
    ]
}
