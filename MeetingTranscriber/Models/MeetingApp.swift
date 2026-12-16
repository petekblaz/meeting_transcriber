import Foundation

/// Call apps we know how to detect. Matching is by bundle ID prefix,
/// so helper processes (e.g. com.microsoft.teams2.helper) map to their app.
enum MeetingApp: String, Codable, CaseIterable, Identifiable, Hashable {
    case zoom, teams, browser, slack, webex, facetime, discord, whatsapp, other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .zoom: "Zoom"
        case .teams: "Microsoft Teams"
        case .browser: "Browser (Meet, etc.)"
        case .slack: "Slack"
        case .webex: "Webex"
        case .facetime: "FaceTime"
        case .discord: "Discord"
        case .whatsapp: "WhatsApp"
        case .other: "Other / manual"
        }
    }

    var bundleIDs: [String] {
        switch self {
        case .zoom: ["us.zoom.xos"]
        case .teams: ["com.microsoft.teams2", "com.microsoft.teams"]
        case .browser: [
            "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
            "company.thebrowser.Browser", "org.mozilla.firefox", "com.apple.Safari",
            "com.apple.WebKit", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        ]
        case .slack: ["com.tinyspeck.slackmacgap"]
        case .webex: ["com.cisco.webexmeetingsapp", "Cisco-Systems.Spark", "com.webex.meetingmanager"]
        case .facetime: ["com.apple.FaceTime"]
        case .discord: ["com.hnc.Discord"]
        case .whatsapp: ["net.whatsapp.WhatsApp", "desktop.WhatsApp"]
        case .other: []
        }
    }

    static func from(bundleID: String) -> MeetingApp? {
        allCases.first { app in
            app.bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        }
    }

    /// Window titles that tell us nothing about which meeting it is.
    static let genericWindowTitles: Set<String> = [
        "Zoom Meeting", "Zoom", "Zoom Workplace", "Microsoft Teams", "Meeting", "",
    ]
}
