import Foundation

/// A named physical location (e.g. "Office") matched by coordinates + radius and/or Wi-Fi network.
struct SavedPlace: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = "Office"
    var address: String = ""
    var latitude: Double?
    var longitude: Double?
    /// Geofence radius in meters around (latitude, longitude).
    var radiusMeters: Double = 200
    /// Optional Wi-Fi SSID (matches immediately when connected to this network).
    var wifiSSID: String = ""

    var hasCoordinates: Bool { latitude != nil && longitude != nil }

    var cleanWifiSSID: String { wifiSSID.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isConfigured: Bool { hasCoordinates || !cleanWifiSSID.isEmpty }

    var subtitle: String {
        var parts: [String] = []
        if hasCoordinates {
            let radius = radiusMeters >= 1000
                ? String(format: "%.1f km", radiusMeters / 1000)
                : "\(Int(radiusMeters)) m"
            parts.append(address.isEmpty ? "Pinned (\(radius))" : "\(radius)")
        }
        if !cleanWifiSSID.isEmpty {
            parts.append("Wi-Fi: \(cleanWifiSSID)")
        }
        return parts.isEmpty ? "Not configured" : parts.joined(separator: " · ")
    }
}

/// How a scheduled recording starts when its time and place match.
enum ScheduleTriggerMode: String, Codable, CaseIterable, Identifiable {
    case askPopup   // Floating top-right popup asking you to confirm
    case autoStart  // Start recording immediately (and show top-right status popup)

    var id: String { rawValue }
    var label: String {
        switch self {
        case .askPopup: "Ask in top-right popup"
        case .autoStart: "Start automatically"
        }
    }
}

/// What audio sources a scheduled recording captures.
enum ScheduleAudioMode: String, Codable, CaseIterable, Identifiable {
    case inPerson   // Microphone only with speaker diarization (in-person office room)
    case call       // Microphone + computer/call audio (Zoom, Teams, hybrid)

    var id: String { rawValue }
    var label: String {
        switch self {
        case .inPerson: "In-person (microphone only)"
        case .call: "Computer call (mic + system audio)"
        }
    }

    var shortLabel: String {
        switch self {
        case .inPerson: "Mic only"
        case .call: "Mic + system"
        }
    }
}

/// A recurring time (+ optional place) rule that triggers a recording or confirmation popup.
struct ScheduledRecording: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = "Office standup"
    var isEnabled: Bool = true
    var timeWindow = TimeWindow(start: 9 * 60 + 15, end: 9 * 60 + 30, weekdays: [2, 3, 4, 5, 6])
    /// SavedPlace ID, or nil to trigger anywhere.
    var placeID: UUID?
    /// Profile ID to use, or nil for automatic / default profile.
    var profileID: UUID?
    var triggerMode: ScheduleTriggerMode = .askPopup
    var autoStop: Bool = true
    var audioMode: ScheduleAudioMode = .inPerson

    func summary(placeName: String?) -> String {
        var parts = [timeWindow.summary]
        if let placeName { parts.append(placeName) }
        if autoStop { parts.append("auto-stop") }
        return parts.joined(separator: " · ")
    }
}

struct ScheduleOccurrence: Equatable, Hashable {
    var start: Date
    var end: Date
}

extension TimeWindow {
    /// If `date` falls inside this recurring window, returns the concrete `[start, end)` dates
    /// for that occurrence. Returns `nil` when `start == end` or outside the window.
    func currentOccurrence(at date: Date, calendar: Calendar = .current) -> ScheduleOccurrence? {
        guard start != end, !weekdays.isEmpty else { return nil }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday else { return nil }
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let todayStart = calendar.startOfDay(for: date)

        func dateAt(dayStart: Date, minutes: Int) -> Date? {
            calendar.date(byAdding: .minute, value: minutes, to: dayStart)
        }

        if start < end {
            guard weekdays.contains(weekday), minute >= start, minute < end,
                  let s = dateAt(dayStart: todayStart, minutes: start),
                  let e = dateAt(dayStart: todayStart, minutes: end) else { return nil }
            return ScheduleOccurrence(start: s, end: e)
        } else {
            // Overnight window, e.g. 23:30–00:15.
            if minute >= start {
                guard weekdays.contains(weekday),
                      let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart),
                      let s = dateAt(dayStart: todayStart, minutes: start),
                      let e = dateAt(dayStart: tomorrowStart, minutes: end) else { return nil }
                return ScheduleOccurrence(start: s, end: e)
            } else if minute < end {
                guard let yesterdayStart = calendar.date(byAdding: .day, value: -1, to: todayStart),
                      let yesterdayWeekday = calendar.dateComponents([.weekday], from: yesterdayStart).weekday,
                      weekdays.contains(yesterdayWeekday),
                      let s = dateAt(dayStart: yesterdayStart, minutes: start),
                      let e = dateAt(dayStart: todayStart, minutes: end) else { return nil }
                return ScheduleOccurrence(start: s, end: e)
            }
            return nil
        }
    }

    /// True when `date` is inside the window or within `leadMinutes` before it starts.
    func isActiveOrApproaching(at date: Date, leadMinutes: Int = 2, calendar: Calendar = .current) -> Bool {
        if currentOccurrence(at: date, calendar: calendar) != nil { return true }
        return currentOccurrence(at: date.addingTimeInterval(Double(leadMinutes) * 60), calendar: calendar) != nil
    }
}
