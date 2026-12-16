import AppKit
import Observation
import SwiftUI

/// Central coordinator: detection → profile → recording → transcript → summary.
@MainActor @Observable
final class AppState {
    static let shared = AppState()

    let settings = AppSettings()
    let store: MeetingStore
    let detector = CallDetector()
    let resolver = MeetingContextResolver()
    let notifications = NotificationManager()
    let locationMonitor = LocationMonitor()
    private(set) var scheduleMonitor: ScheduleMonitor!
    private let popupController = FloatingPopupController()

    /// A call we detected and are asking about (shown in the menu and as a notification).
    struct PendingCall: Equatable {
        var call: CallDetector.ActiveCall
        var context: MeetingContext
        var profileID: UUID?
    }

    /// A scheduled recording waiting for confirmation in the top-right popup.
    struct PendingSchedule: Equatable {
        var schedule: ScheduledRecording
        var occurrence: ScheduleOccurrence
        var matchedPlaceName: String?
        var profileID: UUID?
        var autoStop: Bool
        var isPreview: Bool = false
    }

    /// Auto-stop state for the current recording instance (can be cancelled per-instance).
    struct AutoStopState: Equatable {
        var scheduleName: String
        var stopAt: Date
        var isCancelled: Bool = false
    }

    private(set) var recording: RecordingSession?
    /// Saves the live transcript to disk every few seconds (read by the MCP server).
    private var liveSaveTask: Task<Void, Never>?
    private var autoStopTask: Task<Void, Never>?
    private var pendingExpiryTask: Task<Void, Never>?
    var pendingCall: PendingCall?
    var pendingSchedule: PendingSchedule?
    private(set) var autoStop: AutoStopState?
    private(set) var showRecordingPopup = false
    private(set) var summarizing: Set<UUID> = []
    /// Meetings being transcribed from their recording, with a status text.
    private(set) var transcribing: [UUID: String] = [:]
    var lastError: String?
    /// Meeting shown in the main window.
    var selectedMeetingID: UUID?

    private init() {
        store = MeetingStore(root: settings.outputFolder)
        scheduleMonitor = ScheduleMonitor(
            locationMonitor: locationMonitor,
            schedulesProvider: { [weak settings] in settings?.schedules ?? [] },
            placeProvider: { [weak settings] id in settings?.place(id: id) }
        )
        scheduleMonitor.isBusy = { [weak self] in
            guard let self else { return true }
            return self.isRecording || self.pendingSchedule != nil
        }
        scheduleMonitor.onTrigger = { [weak self] schedule, occurrence, placeName in
            self?.scheduleTriggered(schedule, occurrence: occurrence, matchedPlaceName: placeName)
        }
        detector.onCallStarted = { [weak self] call in self?.callStarted(call) }
        detector.onCallEnded = { [weak self] app in self?.callEnded(app) }
        notifications.onRecord = { [weak self] in self?.recordPendingCall() }
        notifications.onOpenMeeting = { [weak self] id in
            self?.selectedMeetingID = id
            WindowManager.shared.showMain()
        }
        notifications.setUp()
        if settings.detectCalls { detector.start() }
        scheduleMonitor.start()
    }

    var isRecording: Bool { recording != nil }

    func setDetection(_ on: Bool) {
        settings.detectCalls = on
        on ? detector.start() : detector.stop()
    }

    func outputFolderChanged() {
        store.root = settings.outputFolder
        store.reload()
    }

    // MARK: Detection

    private func callStarted(_ call: CallDetector.ActiveCall) {
        if let recording {
            recording.adopt(app: call.app)
            return
        }
        let context = resolver.resolve(app: call.app, pid: call.pid, useCalendar: settings.useCalendar)
        let profile = settings.profile(for: context)
        if profile?.startMode == .never { return }

        if profile?.startMode == .auto {
            Task { await startRecording(context: context, profile: profile) }
            return
        }
        pendingCall = PendingCall(call: call, context: context, profileID: profile?.id)
        notifications.askToRecord(title: context.displayTitle,
                                  app: call.app.displayName,
                                  profileName: profile?.name ?? "Other call")
    }

    private func callEnded(_ app: MeetingApp) {
        if pendingCall?.call.app == app {
            pendingCall = nil
            notifications.removeAsk()
        }
        if settings.autoStopWhenCallEnds, let recording, recording.record.context.app == app {
            Task { await stopRecording() }
        }
    }

    func recordPendingCall() {
        guard let pending = pendingCall else { return }
        pendingCall = nil
        notifications.removeAsk()
        Task { await startRecording(context: pending.context, profile: settings.profile(id: pending.profileID)) }
    }

    func dismissPendingCall() {
        pendingCall = nil
        notifications.removeAsk()
    }

    // MARK: Scheduled recordings

    private func scheduleTriggered(_ schedule: ScheduledRecording, occurrence: ScheduleOccurrence, matchedPlaceName: String?) {
        guard !isRecording, pendingSchedule == nil else { return }
        if schedule.triggerMode == .autoStart {
            Task {
                await startScheduledRecording(
                    schedule: schedule,
                    occurrence: occurrence,
                    profileID: schedule.profileID,
                    autoStop: schedule.autoStop
                )
            }
            return
        }
        pendingSchedule = PendingSchedule(
            schedule: schedule,
            occurrence: occurrence,
            matchedPlaceName: matchedPlaceName,
            profileID: schedule.profileID,
            autoStop: schedule.autoStop
        )
        syncFloatingPopup()
        schedulePendingExpiry(at: occurrence.end)
    }

    /// Opens the top-right confirmation popup for testing a schedule from Settings.
    func previewSchedulePopup(_ schedule: ScheduledRecording) {
        guard !isRecording else { return }
        let now = Date()
        let durationMinutes = max(1, schedule.timeWindow.end > schedule.timeWindow.start
            ? schedule.timeWindow.end - schedule.timeWindow.start
            : (24 * 60 - schedule.timeWindow.start) + schedule.timeWindow.end)
        let occurrence = schedule.timeWindow.currentOccurrence(at: now)
            ?? ScheduleOccurrence(start: now, end: now.addingTimeInterval(Double(durationMinutes) * 60))
        pendingExpiryTask?.cancel()
        pendingExpiryTask = nil
        pendingSchedule = PendingSchedule(
            schedule: schedule,
            occurrence: occurrence,
            matchedPlaceName: settings.place(id: schedule.placeID)?.name,
            profileID: schedule.profileID,
            autoStop: schedule.autoStop,
            isPreview: true
        )
        syncFloatingPopup()
    }

    func confirmPendingSchedule() {
        guard let pending = pendingSchedule else { return }
        pendingSchedule = nil
        pendingExpiryTask?.cancel()
        pendingExpiryTask = nil
        syncFloatingPopup()
        Task {
            await startScheduledRecording(
                schedule: pending.schedule,
                occurrence: pending.occurrence,
                profileID: pending.profileID,
                autoStop: pending.autoStop
            )
        }
    }

    func dismissPendingSchedule() {
        pendingSchedule = nil
        pendingExpiryTask?.cancel()
        pendingExpiryTask = nil
        syncFloatingPopup()
    }

    private func schedulePendingExpiry(at endDate: Date) {
        pendingExpiryTask?.cancel()
        pendingExpiryTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = endDate.timeIntervalSinceNow
                if remaining <= 0 { break }
                try? await Task.sleep(for: .seconds(min(remaining, 10)))
            }
            guard !Task.isCancelled, let self,
                  let pending = self.pendingSchedule, !pending.isPreview else { return }
            self.dismissPendingSchedule()
        }
    }

    private func startScheduledRecording(
        schedule: ScheduledRecording,
        occurrence: ScheduleOccurrence,
        profileID: UUID?,
        autoStop shouldAutoStop: Bool
    ) async {
        let context: MeetingContext
        let micOnly: Bool
        switch schedule.audioMode {
        case .inPerson:
            context = resolver.resolve(app: .other, pid: nil, useCalendar: settings.useCalendar)
            micOnly = true
        case .call:
            let call = detector.activeCalls.values.sorted { $0.since > $1.since }.first
            context = resolver.resolve(app: call?.app ?? .other, pid: call?.pid, useCalendar: settings.useCalendar)
            micOnly = false
        }
        let profile = settings.profile(id: profileID) ?? settings.profile(for: context)
        let titleOverride = (context.calendarTitle ?? "").isEmpty ? schedule.name : nil
        pendingCall = nil
        notifications.removeAsk()

        await startRecording(context: context, profile: profile, titleOverride: titleOverride, micOnly: micOnly)
        guard recording != nil else { return }

        if shouldAutoStop, occurrence.end > Date() {
            autoStop = AutoStopState(scheduleName: schedule.name, stopAt: occurrence.end, isCancelled: false)
            scheduleAutoStopTimer()
        } else {
            autoStop = nil
        }
        showRecordingPopup = true
        syncFloatingPopup()
    }

    func cancelAutoStop() {
        guard autoStop != nil else { return }
        autoStop?.isCancelled = true
        autoStopTask?.cancel()
        autoStopTask = nil
        Diag.log("schedule: auto-stop cancelled for this instance")
        popupController.resizeToFit()
    }

    func restoreAutoStop() {
        guard let current = autoStop, current.stopAt > Date() else { return }
        autoStop?.isCancelled = false
        scheduleAutoStopTimer()
        Diag.log("schedule: auto-stop re-enabled for \(current.stopAt)")
        popupController.resizeToFit()
    }

    func extendAutoStop(minutes: Int) {
        guard var current = autoStop else { return }
        let base = max(Date(), current.stopAt)
        current.stopAt = base.addingTimeInterval(Double(minutes) * 60)
        current.isCancelled = false
        autoStop = current
        scheduleAutoStopTimer()
        Diag.log("schedule: auto-stop extended by \(minutes) min to \(current.stopAt)")
        popupController.resizeToFit()
    }

    func hideRecordingPopup() {
        showRecordingPopup = false
        syncFloatingPopup()
    }

    func showRecordingPopupPanel() {
        guard recording != nil else { return }
        showRecordingPopup = true
        syncFloatingPopup()
    }

    private func scheduleAutoStopTimer() {
        autoStopTask?.cancel()
        guard let target = autoStop, !target.isCancelled else { return }
        let stopAt = target.stopAt
        autoStopTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = stopAt.timeIntervalSinceNow
                if remaining <= 0 { break }
                // Sleep in short slices so wall-clock time stays accurate across Mac sleep/wake.
                try? await Task.sleep(for: .seconds(min(remaining, 5)))
            }
            guard !Task.isCancelled, let self,
                  let current = self.autoStop, !current.isCancelled,
                  Date() >= current.stopAt,
                  self.recording?.phase == .recording else { return }
            Diag.log("schedule: auto-stopping '\(current.scheduleName)'")
            // Detach before calling stopRecording() so it doesn't cancel the task it's running in.
            self.autoStopTask = nil
            await self.stopRecording()
        }
    }

    private func syncFloatingPopup() {
        if pendingSchedule != nil || (recording != nil && showRecordingPopup) {
            popupController.show(rootView: SchedulePopupView().environment(self))
        } else {
            popupController.hide()
        }
    }

    // MARK: Recording

    /// Manual start from the menu. Uses the active call if there is one.
    func startManualRecording(profileID: UUID?) {
        let call = detector.activeCalls.values.sorted { $0.since > $1.since }.first
        let context = resolver.resolve(app: call?.app ?? .other, pid: call?.pid, useCalendar: settings.useCalendar)
        let profile = settings.profile(id: profileID) ?? settings.profile(for: context)
        pendingCall = nil
        notifications.removeAsk()
        dismissPendingSchedule()
        Task { await startRecording(context: context, profile: profile) }
    }

    func startRecording(context: MeetingContext, profile: Profile?, titleOverride: String? = nil, micOnly: Bool = false) async {
        guard recording == nil else { return }
        lastError = nil
        let profile = profile ?? settings.profiles.last ?? Profile.defaults[2]
        var record = MeetingRecord(title: titleOverride ?? context.displayTitle, context: context,
                                   profileID: profile.id, profileName: profile.name, startedAt: Date())
        do {
            record = try store.prepareFolder(for: record)
        } catch {
            lastError = "Could not create meeting folder: \(error.localizedDescription)"
            return
        }
        let session = RecordingSession(record: record, profile: profile)
        recording = session
        do {
            try await session.start(.init(
                sonioxKey: settings.sonioxKey,
                languageHints: settings.languageHintList,
                myName: settings.myName,
                echoCancellation: settings.echoCancellation,
                captureAllSystemAudio: settings.captureAllSystemAudio,
                audioURL: profile.saveAudio ? store.folderURL(for: record).appendingPathComponent("audio.m4a") : nil,
                micOnly: micOnly,
                microphoneUID: settings.microphoneUID
            ))
            store.save(session.record, myName: settings.myName)
            startLiveSaving()
        } catch {
            recording = nil
            lastError = error.localizedDescription
            try? FileManager.default.removeItem(at: store.folderURL(for: record))
        }
    }

    func stopRecording() async {
        guard let session = recording, session.phase == .recording else { return }
        liveSaveTask?.cancel()
        liveSaveTask = nil
        autoStopTask?.cancel()
        autoStopTask = nil
        autoStop = nil
        showRecordingPopup = false
        syncFloatingPopup()
        var record = await session.stop()
        recording = nil
        store.save(record, myName: settings.myName)
        // Live transcript has gaps (no internet, VPN…): redo it from the saved audio.
        if (record.segments.isEmpty || session.hadStreamProblems), store.audioURL(for: record) != nil {
            Diag.log("recording: live transcript incomplete, transcribing from recording")
            record = await transcribeFromRecording(record) ?? record
        }
        if record.segments.isEmpty {
            notifications.notify(title: "Recording saved", body: "\(record.title): nothing was transcribed.", meetingID: record.id)
            return
        }
        await summarize(record, profile: session.profile)
    }

    private func startLiveSaving() {
        liveSaveTask?.cancel()
        liveSaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(MeetingStore.liveSaveInterval))
                guard !Task.isCancelled, let self, let session = self.recording, session.phase == .recording else { return }
                self.store.save(session.liveRecord, myName: self.settings.myName)
            }
        }
    }

    // MARK: Transcribe from recording

    /// Transcribes the saved audio with the Soniox file API and replaces the transcript.
    /// Uses me.m4a + others.m4a when they exist (keeps "me" separate), else the mixed audio.m4a.
    @discardableResult
    func transcribeFromRecording(_ record: MeetingRecord) async -> MeetingRecord? {
        guard transcribing[record.id] == nil, let mixedURL = store.audioURL(for: record) else { return nil }
        transcribing[record.id] = "Uploading…"
        defer { transcribing[record.id] = nil }

        let folder = store.folderURL(for: record)
        let trackURLs = MixedAudioWriter.trackFileNames.mapValues { folder.appendingPathComponent($0) }
        let haveTracks = trackURLs.values.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        let profile = settings.profile(id: record.profileID)
        let transcriber = SonioxFileTranscriber(
            apiKey: settings.sonioxKey, languageHints: settings.languageHintList,
            terms: (profile?.vocabulary ?? []) + [settings.myName] + record.context.participants)
        let id = record.id
        let onStatus: @Sendable (String) -> Void = { status in
            Task { @MainActor in if AppState.shared.transcribing[id] != nil { AppState.shared.transcribing[id] = status } }
        }

        do {
            let transcript = LiveTranscript()
            var seconds: Double = 0
            if haveTracks {
                async let me = transcriber.transcribe(fileURL: trackURLs[.me]!, diarization: false, onStatus: onStatus)
                async let others = transcriber.transcribe(fileURL: trackURLs[.others]!, diarization: true, onStatus: onStatus)
                let (meTokens, othersTokens) = try await (me, others)
                transcript.apply(final: meTokens, partial: [], source: .me)
                transcript.apply(final: othersTokens, partial: [], source: .others)
                seconds = record.duration * 2
            } else {
                let tokens = try await transcriber.transcribe(fileURL: mixedURL, diarization: true, onStatus: onStatus)
                transcript.apply(final: tokens, partial: [], source: .others)
                seconds = record.duration
            }
            var updated = store.meetings.first { $0.id == record.id } ?? record
            updated.segments = transcript.segments
            updated.speakersMixed = haveTracks ? nil : true
            var cost = updated.cost ?? MeetingCost()
            cost.transcriptionSeconds += seconds
            cost.transcriptionUSD += seconds / 3600 * SonioxFileTranscriber.usdPerHour
            updated.cost = cost
            store.save(updated, myName: settings.myName)
            Diag.log("transcribe-from-recording: \(updated.segments.count) segments, tracks=\(haveTracks)")
            return updated
        } catch {
            Diag.log("transcribe-from-recording failed: \(error.localizedDescription)")
            var updated = store.meetings.first { $0.id == record.id } ?? record
            updated.summaryError = "Transcribing from the recording failed: \(error.localizedDescription)"
            store.save(updated, myName: settings.myName)
            return nil
        }
    }

    /// Button action: transcribe from the recording, then write notes.
    func retranscribeAndSummarize(_ record: MeetingRecord) async {
        guard let updated = await transcribeFromRecording(record), !updated.segments.isEmpty else { return }
        await summarize(updated, profile: settings.profile(id: updated.profileID))
    }

    // MARK: Summary

    func summarize(_ record: MeetingRecord, profile: Profile?) async {
        guard !summarizing.contains(record.id) else { return }
        summarizing.insert(record.id)
        defer { summarizing.remove(record.id) }

        let profile = profile ?? settings.profile(id: record.profileID) ?? Profile.defaults[2]
        var record = record
        record.profileID = profile.id
        record.profileName = profile.name
        do {
            let summarizer = Summarizer(apiKey: settings.openRouterKey, model: settings.openRouterModel)
            let output = try await summarizer.summarize(.init(
                myName: settings.myName, language: settings.summaryLanguage,
                profileName: profile.name, instructions: profile.instructions, record: record))
            record.summary = output.text
            record.participants = output.participants
            // A calendar title is what the user named the meeting; window titles ("Chat | …", "Login") are not.
            if (record.context.calendarTitle ?? "").isEmpty, let title = output.title {
                record.title = title
            }
            var cost = record.cost ?? MeetingCost()
            cost.summaryUSD += output.costUSD
            cost.summaryTokens += output.tokens
            record.cost = cost
            record.summaryError = nil
            notifications.notify(title: "Notes ready", body: record.title, meetingID: record.id)
        } catch {
            record.summaryError = error.localizedDescription
            notifications.notify(title: "Summary failed", body: error.localizedDescription, meetingID: record.id)
        }
        store.save(record, myName: settings.myName)
    }
}
