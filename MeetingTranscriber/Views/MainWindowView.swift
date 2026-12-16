import SwiftUI

/// Meeting history (sidebar) + notes and transcript (detail).
struct MainWindowView: View {
    @Environment(AppState.self) private var state
    @State private var search = ""

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $state.selectedMeetingID) {
                    if let recording = state.recording {
                        Section("Now") {
                            HStack {
                                PulsingDot()
                                Text(recording.record.title).lineLimit(1)
                            }
                            .tag(recording.record.id)
                        }
                    }
                    ForEach(groupedMeetings, id: \.0) { day, meetings in
                        Section(day) {
                            ForEach(meetings) { meeting in
                                MeetingRow(meeting: meeting).tag(meeting.id)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .searchable(text: $search, placement: .sidebar)
                .overlay {
                    if state.store.meetings.isEmpty && state.recording == nil {
                        ContentUnavailableView("No meetings yet", systemImage: "waveform",
                                               description: Text("Join a Zoom or Teams call, or press Record in the menu bar."))
                    }
                }
                Divider()
                CostFooter()
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let id = state.selectedMeetingID, let recording = state.recording, recording.record.id == id {
                LiveTranscriptView(session: recording)
            } else if let id = state.selectedMeetingID, let meeting = state.store.meetings.first(where: { $0.id == id }) {
                MeetingDetailView(meeting: meeting)
                    .id(meeting.id)
            } else {
                ContentUnavailableView("Select a meeting", systemImage: "doc.text")
            }
        }
        .onAppear { state.store.reload() }
    }

    private var groupedMeetings: [(String, [MeetingRecord])] {
        let recordingID = state.recording?.record.id
        let filtered = state.store.meetings.filter { meeting in
            meeting.id != recordingID && (search.isEmpty
                || meeting.title.localizedCaseInsensitiveContains(search)
                || meeting.profileName.localizedCaseInsensitiveContains(search)
                || meeting.people.contains { $0.localizedCaseInsensitiveContains(search) }
                || (meeting.summary ?? "").localizedCaseInsensitiveContains(search))
        }
        var groups: [(String, [MeetingRecord])] = []
        for meeting in filtered {
            let day = Self.dayLabel(meeting.startedAt)
            if groups.last?.0 == day { groups[groups.count - 1].1.append(meeting) } else { groups.append((day, [meeting])) }
        }
        return groups
    }

    private static func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

struct MeetingRow: View {
    @Environment(AppState.self) private var state
    let meeting: MeetingRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.title).lineLimit(1)
            HStack(spacing: 4) {
                Text(meeting.startedAt.formatted(date: .omitted, time: .shortened))
                Text("·")
                Text(meeting.profileName)
                if state.summarizing.contains(meeting.id) {
                    ProgressView().controlSize(.mini)
                } else if meeting.summaryError != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// Transcript that updates while the call is running.
struct LiveTranscriptView: View {
    @Environment(AppState.self) private var state
    let session: RecordingSession

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PulsingDot()
                Text(session.record.title).font(.title2.bold())
                Spacer()
                if let autoStop = state.autoStop, !autoStop.isCancelled {
                    HStack(spacing: 6) {
                        Label("Auto-stops \(autoStop.stopAt.formatted(date: .omitted, time: .shortened))", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Keep going") { state.cancelAutoStop() }
                            .controlSize(.small)
                            .help("Cancel auto-stop for this recording")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
                CopyButton { session.transcript.segments.formatted(myName: state.settings.myName) }
                    .disabled(session.transcript.segments.isEmpty)
                    .help("Copy the transcript so far")
                Button {
                    Task { await state.stopRecording() }
                } label: {
                    Label("Stop & summarize", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.phase != .recording)
            }
            .padding()
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(session.transcript.segments) { segment in
                            SegmentRow(segment: segment, myName: state.settings.myName)
                        }
                        ForEach([AudioSource.me, .others], id: \.self) { source in
                            if let text = session.transcript.partial[source], !text.isEmpty {
                                Text(text).foregroundStyle(.secondary).italic()
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding()
                    .textSelection(.enabled)
                }
                .onChange(of: session.transcript.segments.count) {
                    withAnimation { proxy.scrollTo("bottom") }
                }
            }
        }
    }
}

struct SegmentRow: View {
    let segment: TranscriptSegment
    let myName: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(segment.startMs.timestampString)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 52, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(segment.speakerName(myName: myName))
                    .font(.caption.bold())
                    .foregroundStyle(segment.source == .me ? Color.accentColor : speakerColor)
                Text(segment.text.trimmingCharacters(in: .whitespaces))
            }
        }
    }

    private var speakerColor: Color {
        let palette: [Color] = [.orange, .green, .purple, .pink, .teal, .brown, .indigo]
        let n = Int(segment.speaker ?? "") ?? 0
        return palette[abs(n) % palette.count]
    }
}
