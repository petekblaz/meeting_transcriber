import AppKit
import ApplicationServices
import EventKit

/// Figures out WHICH meeting a call is: calendar event (title, Zoom ID, attendees)
/// and the call window title (needs Accessibility permission, optional).
@MainActor
final class MeetingContextResolver {
    private let eventStore = EKEventStore()

    var calendarAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func requestCalendarAccess() async -> Bool {
        (try? await eventStore.requestFullAccessToEvents()) ?? false
    }

    static var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func resolve(app: MeetingApp, pid: pid_t?, useCalendar: Bool) -> MeetingContext {
        var context = MeetingContext(app: app)
        context.windowTitle = windowTitle(app: app, pid: pid)
        if let title = context.windowTitle {
            context.meetingIDs += Self.meetingIDs(in: title)
        }
        if useCalendar, calendarAuthorized, let event = currentEvent(for: app) {
            context.calendarTitle = event.title
            let text = [event.location, event.notes, event.url?.absoluteString].compactMap { $0 }.joined(separator: "\n")
            context.meetingIDs += Self.meetingIDs(in: text)
            context.participants = (event.attendees ?? []).compactMap { attendee in
                if let name = attendee.name, !name.isEmpty { return name }
                let url = attendee.url.absoluteString
                return url.hasPrefix("mailto:") ? String(url.dropFirst(7)) : nil
            }
        }
        return context
    }

    // MARK: Calendar

    /// The event happening now, preferring one whose link matches the call app.
    private func currentEvent(for app: MeetingApp) -> EKEvent? {
        let now = Date()
        let predicate = eventStore.predicateForEvents(withStart: now.addingTimeInterval(-6 * 3600),
                                                      end: now.addingTimeInterval(3600), calendars: nil)
        let candidates = eventStore.events(matching: predicate).filter { event in
            !event.isAllDay
                && event.startDate.addingTimeInterval(-15 * 60) <= now
                && event.endDate.addingTimeInterval(10 * 60) >= now
        }
        func linkMatches(_ event: EKEvent) -> Bool {
            let text = [event.location, event.notes, event.url?.absoluteString].compactMap { $0 }.joined().lowercased()
            switch app {
            case .zoom: return text.contains("zoom.us")
            case .teams: return text.contains("teams.microsoft.com") || text.contains("teams.live.com")
            case .browser: return text.contains("meet.google.com")
            case .webex: return text.contains("webex.com")
            default: return false
            }
        }
        // Closest start time wins; events with a matching meeting link win over others.
        return candidates.min { a, b in
            let la = linkMatches(a), lb = linkMatches(b)
            if la != lb { return la }
            return abs(a.startDate.timeIntervalSince(now)) < abs(b.startDate.timeIntervalSince(now))
        }
    }

    /// Zoom meeting IDs, Teams meeting links and Google Meet codes found in text.
    static func meetingIDs(in text: String) -> [String] {
        let patterns = [
            #"zoom\.us/(?:j|my|w)/([A-Za-z0-9.]+)"#,
            #"(?:Meeting ID|ID sestanka)[:\s]*([\d ]{9,13})"#,
            #"(teams\.microsoft\.com/l/meetup-join/[^\s"<>]+)"#,
            #"(teams\.live\.com/meet/\d+)"#,
            #"meet\.google\.com/([a-z]{3}-[a-z]{4}-[a-z]{3})"#,
            #"\b([a-z]{3}-[a-z]{4}-[a-z]{3})\b"#,
        ]
        var result: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) where match.numberOfRanges > 1 {
                if let r = Range(match.range(at: 1), in: text) {
                    let id = text[r].replacingOccurrences(of: " ", with: "")
                    if !result.contains(id) { result.append(id) }
                }
            }
        }
        return result
    }

    // MARK: Window titles (Accessibility)

    private func windowTitle(app: MeetingApp, pid: pid_t?) -> String? {
        guard Self.accessibilityTrusted else { return nil }
        // Helpers (e.g. Teams audio helper) have no windows; use the main app process.
        let running = NSWorkspace.shared.runningApplications.filter { candidate in
            guard let id = candidate.bundleIdentifier, candidate.activationPolicy == .regular else { return false }
            return MeetingApp.from(bundleID: id) == app
        }
        let preferred = running.first { $0.processIdentifier == pid } ?? running.first
        guard let process = preferred else { return nil }

        let element = AXUIElementCreateApplication(process.processIdentifier)
        // Electron apps (Teams, Slack) only expose their UI tree when asked.
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        let titles = windows.compactMap { window -> String? in
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
            return (title as? String)?.trimmingCharacters(in: .whitespaces)
        }
        let cleaned = titles
            .map { $0.replacingOccurrences(of: " | Microsoft Teams", with: "") }
            .filter { !MeetingApp.genericWindowTitles.contains($0) }
        // Prefer titles that look like a call window.
        let callHints = ["meeting", "call", "sestanek", "klic", "meet -", "huddle"]
        return cleaned.first { title in callHints.contains { title.lowercased().contains($0) } } ?? cleaned.first
    }
}
