import SwiftUI

/// The panel that opens from the menu bar icon.
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @State private var manualProfileID: UUID?
    @State private var showCosts = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let recording = state.recording {
                RecordingCard(session: recording)
            } else if let pending = state.pendingSchedule {
                pendingScheduleCard(pending)
            } else if let pending = state.pendingCall {
                pendingCard(pending)
            } else {
                idleCard
            }

            if let error = state.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !recentMeetings.isEmpty {
                Divider()
                recentSection
            }

            Divider()
            costSection

            if state.settings.sonioxKey.isEmpty || state.settings.openRouterKey.isEmpty {
                Button {
                    WindowManager.shared.showSettings()
                } label: {
                    Label("Add your API keys in Settings", systemImage: "key.fill")
                }
                .buttonStyle(.link)
            }

            Divider()

            HStack {
                Button("Meetings") { WindowManager.shared.showMain() }
                Button("Settings") { WindowManager.shared.showSettings() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var recentMeetings: [MeetingRecord] {
        let recordingID = state.recording?.record.id
        return Array(state.store.meetings.filter { $0.id != recordingID }.prefix(5))
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent").font(.caption).foregroundStyle(.secondary)
            ForEach(recentMeetings) { meeting in
                Button {
                    state.selectedMeetingID = meeting.id
                    WindowManager.shared.showMain()
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(meeting.title).lineLimit(1)
                            Text("\(meeting.startedAt.formatted(.relative(presentation: .named))) · \(meeting.profileName)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if state.summarizing.contains(meeting.id) {
                            ProgressView().controlSize(.mini)
                        } else if meeting.summaryError != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverRowStyle())
            }
        }
    }

    private var costSection: some View {
        let today = CostTotals.period(.today, in: state.store.meetings)
        let month = CostTotals.period(.month, in: state.store.meetings)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Cost this month").font(.caption).foregroundStyle(.secondary)
                Text("Transcription \(month.transcription.usdString) · AI \(month.summary.usdString)")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(month.total.usdString).font(.headline)
                Text("today \(today.total.usdString)").font(.caption2).foregroundStyle(.tertiary)
            }
            .monospacedDigit()
            Button { showCosts.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .popover(isPresented: $showCosts, arrowEdge: .trailing) {
                    CostBreakdownView(meetings: state.store.meetings)
                }
        }
    }

    private var idleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not recording").font(.headline)
                    Text(state.settings.detectCalls ? "Watching for Zoom, Teams and other calls" : "Call detection is off")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { state.settings.detectCalls }, set: { state.setDetection($0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help("Detect calls automatically")
            }
            HStack {
                ProfilePicker(selection: $manualProfileID, automaticLabel: "Auto profile")
                Button {
                    state.startManualRecording(profileID: manualProfileID)
                } label: {
                    Label("Record", systemImage: "record.circle")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
        }
    }

    private func pendingScheduleCard(_ pending: AppState.PendingSchedule) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "calendar.badge.clock").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pending.schedule.name).font(.headline)
                    HStack(spacing: 4) {
                        Text("\(pending.occurrence.start.formatted(date: .omitted, time: .shortened))–\(pending.occurrence.end.formatted(date: .omitted, time: .shortened))")
                        if let place = pending.matchedPlaceName {
                            Text("· \(place)")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("Auto-stop at \(pending.occurrence.end.formatted(date: .omitted, time: .shortened))", isOn: Binding(
                get: { state.pendingSchedule?.autoStop ?? false },
                set: { state.pendingSchedule?.autoStop = $0 }
            ))
            .toggleStyle(.checkbox)
            .font(.callout)
            HStack {
                ProfilePicker(selection: Binding(
                    get: { state.pendingSchedule?.profileID },
                    set: { state.pendingSchedule?.profileID = $0 }
                ), automaticLabel: "Auto profile")
                Button("Record") { state.confirmPendingSchedule() }
                    .buttonStyle(.borderedProminent).tint(.red)
                Button("Skip") { state.dismissPendingSchedule() }
            }
        }
    }

    private func pendingCard(_ pending: AppState.PendingCall) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "phone.fill").foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(pending.call.app.displayName) call detected").font(.headline)
                    Text(pending.context.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if !pending.context.participants.isEmpty {
                Text("With: " + pending.context.participants.prefix(6).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                ProfilePicker(selection: Binding(
                    get: { state.pendingCall?.profileID },
                    set: { state.pendingCall?.profileID = $0 }
                ), automaticLabel: "Other call")
                Button("Record") { state.recordPendingCall() }
                    .buttonStyle(.borderedProminent).tint(.red)
                Button("Ignore") { state.dismissPendingCall() }
            }
        }
    }
}

struct RecordingCard: View {
    @Environment(AppState.self) private var state
    let session: RecordingSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PulsingDot()
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.phase == .stopping ? "Finishing…" : "Recording").font(.headline)
                    Text("\(session.record.title) · \(session.profile.name)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(session.record.duration.durationString)
                        Text("≈ \(session.liveCostUSD.usdString)").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .monospacedDigit().foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                let last = session.transcript.segments.suffix(3)
                if last.isEmpty && session.transcript.partial.values.allSatisfy(\.isEmpty) {
                    Text("Listening…").foregroundStyle(.tertiary)
                }
                ForEach(last) { segment in
                    Text("**\(segment.speakerName(myName: state.settings.myName)):** \(segment.text)")
                        .lineLimit(2)
                }
                ForEach([AudioSource.me, .others], id: \.self) { source in
                    if let text = session.transcript.partial[source], !text.isEmpty {
                        Text(text).foregroundStyle(.secondary).italic().lineLimit(1)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))

            ForEach(session.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }

            if let autoStop = state.autoStop {
                autoStopBanner(autoStop)
            }

            HStack {
                Button {
                    Task { await state.stopRecording() }
                } label: {
                    Label("Stop & summarize", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.phase != .recording)
                Button("Live transcript") {
                    state.selectedMeetingID = session.record.id
                    WindowManager.shared.showMain()
                }
                if !state.showRecordingPopup && state.autoStop != nil {
                    Spacer(minLength: 0)
                    Button {
                        state.showRecordingPopupPanel()
                    } label: {
                        Image(systemName: "macwindow.on.rectangle")
                    }
                    .buttonStyle(.borderless)
                    .help("Show floating top-right controls")
                }
            }
        }
    }

    private func autoStopBanner(_ autoStop: AppState.AutoStopState) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 6) {
                Image(systemName: autoStop.isCancelled ? "clock.badge.xmark" : "clock")
                    .foregroundStyle(autoStop.isCancelled ? Color.secondary : Color.orange)
                if autoStop.isCancelled {
                    Text("Auto-stop off")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if autoStop.stopAt > context.date {
                        Button("Re-enable") { state.restoreAutoStop() }
                            .controlSize(.mini)
                    }
                } else {
                    let remaining = max(0, Int(autoStop.stopAt.timeIntervalSince(context.date).rounded(.up)))
                    Text("Auto-stops \(autoStop.stopAt.formatted(date: .omitted, time: .shortened)) (\(TimeInterval(remaining).durationString))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("+5m") { state.extendAutoStop(minutes: 5) }
                        .controlSize(.mini)
                        .help("Delay auto-stop by 5 minutes")
                    Button("Cancel") { state.cancelAutoStop() }
                        .controlSize(.mini)
                        .help("Cancel auto-stop for this recording")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(.red)
            .frame(width: 10, height: 10)
            .opacity(on ? 1 : 0.35)
            .animation(.easeInOut(duration: 0.8).repeatForever(), value: on)
            .onAppear { on = true }
    }
}

/// Picker over the user's profiles. `nil` = let the app choose.
struct ProfilePicker: View {
    @Environment(AppState.self) private var state
    @Binding var selection: UUID?
    var automaticLabel: String

    var body: some View {
        Picker("Profile", selection: $selection) {
            Text(automaticLabel).tag(UUID?.none)
            Divider()
            ForEach(state.settings.profiles) { profile in
                Text(profile.name).tag(UUID?.some(profile.id))
            }
        }
        .labelsHidden()
    }
}

/// Plain row that highlights on hover, like a menu item.
struct HoverRowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0))
            )
            .onHover { hovering = $0 }
    }
}
