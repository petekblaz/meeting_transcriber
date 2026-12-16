import Foundation
import Observation

/// Saves each meeting in its own folder:
///   <output>/2026-10-07 0900 Daily standup/
///     meeting.json   (everything, used by the app)
///     summary.md     (notes)
///     transcript.md  (full transcript)
///     audio.m4a      (optional recording)
@MainActor @Observable
final class MeetingStore {
    private(set) var meetings: [MeetingRecord] = []
    var root: URL

    init(root: URL) {
        self.root = root
        reload()
    }

    /// While recording, the app saves the meeting this often, so other tools (the MCP server) can read it live.
    static let liveSaveInterval: TimeInterval = 5

    func reload() {
        meetings = Self.loadRecords(in: root)
    }

    /// Reads every <root>/*/meeting.json, newest first.
    static func loadRecords(in root: URL) -> [MeetingRecord] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = Self.decoder
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("meeting.json")),
                  var record = try? decoder.decode(MeetingRecord.self, from: data) else { return nil }
            record.folderName = folder.lastPathComponent
            // Meetings from before cost tracking: estimate transcription from length × 2 streams.
            if record.cost == nil, record.endedAt != nil {
                let seconds = record.duration * 2
                record.cost = MeetingCost(transcriptionSeconds: seconds, transcriptionUSD: MeetingCost.transcription(seconds: seconds))
            }
            return record
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    /// Creates the folder for a new meeting and returns the record with `folderName` set.
    func prepareFolder(for record: MeetingRecord) throws -> MeetingRecord {
        var record = record
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let safeTitle = record.title
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>\n"))
            .joined(separator: "-")
            .prefix(60)
        var name = "\(formatter.string(from: record.startedAt)) \(safeTitle)"
        var counter = 2
        while FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
            name = "\(formatter.string(from: record.startedAt)) \(safeTitle) \(counter)"
            counter += 1
        }
        try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        record.folderName = name
        return record
    }

    func folderURL(for record: MeetingRecord) -> URL {
        root.appendingPathComponent(record.folderName, isDirectory: true)
    }

    func audioURL(for record: MeetingRecord) -> URL? {
        guard let name = record.audioFileName else { return nil }
        let url = folderURL(for: record).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func save(_ record: MeetingRecord, myName: String) {
        let folder = folderURL(for: record)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if let data = try? Self.encoder.encode(record) {
            try? data.write(to: folder.appendingPathComponent("meeting.json"), options: .atomic)
        }

        var header = """
        # \(record.title)

        \(record.startedAt.formatted(date: .long, time: .shortened)) · \(record.context.app.displayName) · \(record.profileName) · \(record.duration.durationString)
        """
        if !record.people.isEmpty { header += "\nWith: \(record.people.joined(separator: ", "))" }
        let transcript = header + "\n\n" + record.segments.formatted(myName: myName) + "\n"
        try? transcript.write(to: folder.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)

        if let summary = record.summary {
            try? (header + "\n\n" + summary + "\n")
                .write(to: folder.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)
        }

        if let index = meetings.firstIndex(where: { $0.id == record.id }) {
            meetings[index] = record
        } else {
            meetings.insert(record, at: 0)
        }
    }

    func delete(_ record: MeetingRecord) throws {
        try FileManager.default.trashItem(at: folderURL(for: record), resultingItemURL: nil)
        meetings.removeAll { $0.id == record.id }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
