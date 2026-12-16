import Foundation
import Observation

enum SummaryLanguage: String, CaseIterable, Identifiable {
    case meeting, slovenian, english
    var id: String { rawValue }
    var label: String {
        switch self {
        case .meeting: "Same as the meeting"
        case .slovenian: "Slovenian"
        case .english: "English"
        }
    }
    var promptText: String {
        switch self {
        case .meeting: "the main language spoken in the meeting"
        case .slovenian: "Slovenian"
        case .english: "English"
        }
    }
}

/// User settings. Simple values live in UserDefaults, API keys in the Keychain,
/// profiles in ~/Library/Application Support/MeetingTranscriber/profiles.json.
@MainActor @Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var myName: String { didSet { defaults.set(myName, forKey: "myName") } }
    var openRouterModel: String { didSet { defaults.set(openRouterModel, forKey: "openRouterModel") } }
    var languageHints: String { didSet { defaults.set(languageHints, forKey: "languageHints") } }
    var summaryLanguage: SummaryLanguage { didSet { defaults.set(summaryLanguage.rawValue, forKey: "summaryLanguage") } }
    var outputFolderPath: String { didSet { defaults.set(outputFolderPath, forKey: "outputFolderPath") } }
    var echoCancellation: Bool { didSet { defaults.set(echoCancellation, forKey: "echoCancellation") } }
    var captureAllSystemAudio: Bool { didSet { defaults.set(captureAllSystemAudio, forKey: "captureAllSystemAudio") } }
    var detectCalls: Bool { didSet { defaults.set(detectCalls, forKey: "detectCalls") } }
    var useCalendar: Bool { didSet { defaults.set(useCalendar, forKey: "useCalendar") } }
    var autoStopWhenCallEnds: Bool { didSet { defaults.set(autoStopWhenCallEnds, forKey: "autoStopWhenCallEnds") } }
    /// Core Audio UID of the chosen microphone; empty string means macOS default input.
    var microphoneUID: String { didSet { defaults.set(microphoneUID, forKey: "microphoneUID") } }
    /// Last known display name of `microphoneUID` (shown if the device is disconnected).
    var microphoneName: String { didSet { defaults.set(microphoneName, forKey: "microphoneName") } }

    var sonioxKey: String { didSet { Keychain.set(sonioxKey, for: "soniox") } }
    var openRouterKey: String { didSet { Keychain.set(openRouterKey, for: "openrouter") } }

    var profiles: [Profile] { didSet { saveJSON(profiles, to: Self.profilesURL) } }
    var places: [SavedPlace] { didSet { saveJSON(places, to: Self.placesURL) } }
    var schedules: [ScheduledRecording] { didSet { saveJSON(schedules, to: Self.schedulesURL) } }

    static let defaultModel = "google/gemini-3.5-flash-lite"

    init() {
        defaults.register(defaults: [
            "myName": NSFullUserName().components(separatedBy: " ").first ?? "",
            "openRouterModel": Self.defaultModel,
            "languageHints": "sl, en",
            "summaryLanguage": SummaryLanguage.meeting.rawValue,
            "outputFolderPath": FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Documents/Meeting Transcriber").path,
            "echoCancellation": false,
            "captureAllSystemAudio": false,
            "detectCalls": true,
            "useCalendar": false,
            "autoStopWhenCallEnds": true,
            "microphoneUID": "",
            "microphoneName": "",
        ])
        myName = defaults.string(forKey: "myName") ?? ""
        openRouterModel = defaults.string(forKey: "openRouterModel") ?? Self.defaultModel
        languageHints = defaults.string(forKey: "languageHints") ?? "sl, en"
        summaryLanguage = SummaryLanguage(rawValue: defaults.string(forKey: "summaryLanguage") ?? "") ?? .meeting
        outputFolderPath = defaults.string(forKey: "outputFolderPath") ?? ""
        echoCancellation = defaults.bool(forKey: "echoCancellation")
        captureAllSystemAudio = defaults.bool(forKey: "captureAllSystemAudio")
        detectCalls = defaults.bool(forKey: "detectCalls")
        useCalendar = defaults.bool(forKey: "useCalendar")
        autoStopWhenCallEnds = defaults.bool(forKey: "autoStopWhenCallEnds")
        microphoneUID = defaults.string(forKey: "microphoneUID") ?? ""
        microphoneName = defaults.string(forKey: "microphoneName") ?? ""
        sonioxKey = Keychain.get("soniox") ?? ""
        openRouterKey = Keychain.get("openrouter") ?? ""
        profiles = Self.loadJSON([Profile].self, from: Self.profilesURL) ?? Profile.defaults
        places = Self.loadJSON([SavedPlace].self, from: Self.placesURL) ?? []
        schedules = Self.loadJSON([ScheduledRecording].self, from: Self.schedulesURL) ?? []
    }

    var outputFolder: URL { URL(fileURLWithPath: (outputFolderPath as NSString).expandingTildeInPath) }

    var languageHintList: [String] {
        languageHints.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }

    /// First profile (top to bottom) whose rules match the call, or nil.
    func profile(for context: MeetingContext, at date: Date = Date()) -> Profile? {
        profiles.first { $0.matches(context, at: date) }
    }

    func profile(id: UUID?) -> Profile? {
        profiles.first { $0.id == id }
    }

    func place(id: UUID?) -> SavedPlace? {
        guard let id else { return nil }
        return places.first { $0.id == id }
    }

    // MARK: App Support JSON files

    private static var appSupportDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MeetingTranscriber", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var profilesURL: URL { appSupportDir.appendingPathComponent("profiles.json") }
    private static var placesURL: URL { appSupportDir.appendingPathComponent("places.json") }
    private static var schedulesURL: URL { appSupportDir.appendingPathComponent("schedules.json") }

    private static func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func saveJSON<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
