import AppKit
import Foundation

/// Watches enabled `ScheduledRecording` rules and fires `onTrigger` when both the time window
/// and (optional) saved place match.
@MainActor
final class ScheduleMonitor {
    struct OccurrenceKey: Hashable {
        var scheduleID: UUID
        var windowStart: Date
    }

    var onTrigger: ((ScheduledRecording, ScheduleOccurrence, String?) -> Void)?
    var isBusy: () -> Bool = { false }

    private let locationMonitor: LocationMonitor
    private let schedulesProvider: () -> [ScheduledRecording]
    private let placeProvider: (UUID) -> SavedPlace?

    private var loopTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var handledOccurrences: [OccurrenceKey: Date] = [:]
    private var isEvaluating = false

    init(
        locationMonitor: LocationMonitor,
        schedulesProvider: @escaping () -> [ScheduledRecording],
        placeProvider: @escaping (UUID) -> SavedPlace?
    ) {
        self.locationMonitor = locationMonitor
        self.schedulesProvider = schedulesProvider
        self.placeProvider = placeProvider
    }

    func start() {
        guard loopTask == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkNow() }
        }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self { await self.evaluate() }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func checkNow() {
        Task { @MainActor in await self.evaluate() }
    }

    func markHandled(scheduleID: UUID, windowStart: Date) {
        handledOccurrences[OccurrenceKey(scheduleID: scheduleID, windowStart: windowStart)] = Date()
    }

    private func evaluate() async {
        guard !isEvaluating else { return }
        isEvaluating = true
        defer { isEvaluating = false }

        let now = Date()
        pruneHandled(before: now.addingTimeInterval(-36 * 3600))

        let enabled = schedulesProvider().filter(\.isEnabled)
        guard !enabled.isEmpty else { return }

        // Pre-warm location up to 2 minutes before a location-bound schedule starts,
        // so we have a fresh fix ready the moment the window opens.
        let needsPrewarm = enabled.contains { schedule in
            guard let placeID = schedule.placeID,
                  let place = placeProvider(placeID),
                  place.hasCoordinates,
                  schedule.timeWindow.isActiveOrApproaching(at: now, leadMinutes: 2) else { return false }
            if let occ = schedule.timeWindow.currentOccurrence(at: now),
               handledOccurrences[OccurrenceKey(scheduleID: schedule.id, windowStart: occ.start)] != nil {
                return false
            }
            // No GPS fetch needed if Wi-Fi already matches.
            if case .matchedWiFi = locationMonitor.matchStatus(for: place) { return false }
            return true
        }
        if needsPrewarm && locationMonitor.isAuthorized {
            _ = await locationMonitor.fetchCurrentLocation(maxAge: 60, timeout: 10)
        }

        guard !isBusy() else { return }

        for schedule in enabled {
            guard let occurrence = schedule.timeWindow.currentOccurrence(at: now) else { continue }
            let key = OccurrenceKey(scheduleID: schedule.id, windowStart: occurrence.start)
            guard handledOccurrences[key] == nil else { continue }

            var matchedPlaceName: String?
            if let placeID = schedule.placeID {
                guard let place = placeProvider(placeID), place.isConfigured else { continue }
                var match = locationMonitor.matchStatus(for: place)
                if !match.isMatched, place.hasCoordinates, locationMonitor.isAuthorized {
                    _ = await locationMonitor.fetchCurrentLocation(maxAge: 60, timeout: 10)
                    match = locationMonitor.matchStatus(for: place)
                }
                guard match.isMatched else { continue }
                matchedPlaceName = place.name
            }

            handledOccurrences[key] = now
            Diag.log("schedule: triggered '\(schedule.name)' place=\(matchedPlaceName ?? "anywhere") mode=\(schedule.triggerMode.rawValue)")
            onTrigger?(schedule, occurrence, matchedPlaceName)
            return
        }
    }

    private func pruneHandled(before cutoff: Date) {
        handledOccurrences = handledOccurrences.filter { $0.value >= cutoff }
    }
}
