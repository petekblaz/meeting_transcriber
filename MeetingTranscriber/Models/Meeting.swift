import Foundation

/// Everything we know about the call that is happening, used to pick a profile.
struct MeetingContext: Codable, Hashable {
    var app: MeetingApp
    var windowTitle: String?
    var calendarTitle: String?
    var participants: [String] = []
    /// Zoom meeting IDs / Teams links found in the calendar event or window.
    var meetingIDs: [String] = []

    /// Best human title for the meeting.
    var displayTitle: String {
        if let t = calendarTitle, !t.isEmpty { return t }
        if let t = windowTitle, !t.isEmpty, !MeetingApp.genericWindowTitles.contains(t) { return t }
        return app == .other ? "Recording" : "\(app.displayName) call"
    }
}

/// Who said it: me (my microphone) or someone else (the call app's audio).
enum AudioSource: String, Codable {
    case me, others
}

struct TranscriptSegment: Codable, Identifiable, Hashable {
    var id = UUID()
    var source: AudioSource
    /// Soniox diarization label for `others` ("1", "2"...), nil for me.
    var speaker: String?
    var startMs: Int
    var endMs: Int
    var text: String
    var language: String?

    func speakerName(myName: String) -> String {
        switch source {
        case .me: myName.isEmpty ? "Me" : "\(myName) (me)"
        case .others: "Speaker \(speaker ?? "?")"
        }
    }
}

/// A finished (or in-progress) recorded meeting, stored as meeting.json in its folder.
struct MeetingRecord: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var context: MeetingContext
    var profileID: UUID?
    var profileName: String
    var startedAt: Date
    var endedAt: Date?
    var segments: [TranscriptSegment] = []
    var summary: String?
    var summaryError: String?
    var audioFileName: String?
    var cost: MeetingCost?
    /// Transcribed from the mixed audio.m4a: "me" can't be told apart from the others.
    var speakersMixed: Bool?
    /// Other people in the meeting, found by the AI from the transcript. nil = not summarized yet.
    var participants: [String]?
    /// Folder name inside the output folder. Set by MeetingStore.
    var folderName: String = ""

    var duration: TimeInterval { (endedAt ?? Date()).timeIntervalSince(startedAt) }

    /// Who was there: AI-detected names, else the calendar invite list.
    var people: [String] {
        if let participants, !participants.isEmpty { return participants }
        return context.participants
    }
}

extension Int {
    /// 83_000 -> "01:23", 3_723_000 -> "1:02:03"
    var timestampString: String {
        let total = self / 1000
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

extension TimeInterval {
    var durationString: String { Int(self * 1000).timestampString }
}
