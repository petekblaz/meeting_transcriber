import AppKit
import SwiftUI

struct MeetingDetailView: View {
    @Environment(AppState.self) private var state
    let meeting: MeetingRecord

    enum Tab: String, CaseIterable { case notes = "Notes", transcript = "Transcript" }
    @State private var tab: Tab = .notes
    @State private var regenerateProfileID: UUID?
    @State private var confirmDelete = false
    @State private var confirmRetranscribe = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch tab {
            case .notes: notes
            case .transcript: transcript
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([state.store.folderURL(for: meeting)])
                } label: { Label("Show in Finder", systemImage: "folder") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
            }
        }
        .confirmationDialog("Move this meeting to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                try? state.store.delete(meeting)
                state.selectedMeetingID = nil
            }
        }
        .confirmationDialog("Transcribe again from the recording?", isPresented: $confirmRetranscribe) {
            Button("Transcribe and write new notes") { Task { await state.retranscribeAndSummarize(meeting) } }
        } message: {
            Text("This replaces the current transcript and notes. Costs about \((meeting.duration * 2 / 3600 * SonioxFileTranscriber.usdPerHour).usdString).")
        }
        .onAppear { regenerateProfileID = meeting.profileID }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(meeting.title).font(.title2.bold()).textSelection(.enabled)
            HStack(spacing: 6) {
                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·"); Text(meeting.context.app.displayName)
                Text("·"); Text(meeting.duration.durationString)
                Text("·"); Text(meeting.profileName)
            }
            .font(.callout).foregroundStyle(.secondary)
            if !meeting.people.isEmpty {
                Text("With: " + meeting.people.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            MeetingCostLine(cost: meeting.cost)
                .font(.caption).foregroundStyle(.secondary)
            if let audio = state.store.audioURL(for: meeting) {
                AudioPlayerBar(url: audio)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    private var isTranscribing: Bool { state.transcribing[meeting.id] != nil }

    private var notes: some View {
        VStack(spacing: 0) {
            HStack {
                ProfilePicker(selection: $regenerateProfileID, automaticLabel: "Same profile")
                    .frame(maxWidth: 200)
                Button {
                    let profile = state.settings.profile(id: regenerateProfileID ?? meeting.profileID)
                    Task { await state.summarize(meeting, profile: profile) }
                } label: {
                    Label(meeting.summary == nil ? "Summarize" : "Regenerate", systemImage: "sparkles")
                }
                .disabled(state.summarizing.contains(meeting.id) || meeting.segments.isEmpty || isTranscribing)
                if state.store.audioURL(for: meeting) != nil {
                    Button {
                        if meeting.segments.isEmpty {
                            Task { await state.retranscribeAndSummarize(meeting) }
                        } else {
                            confirmRetranscribe = true
                        }
                    } label: {
                        Label("Transcribe from recording", systemImage: "waveform.badge.magnifyingglass")
                    }
                    .help("Upload the saved audio to Soniox and transcribe it again (e.g. after the internet dropped during the call)")
                    .disabled(isTranscribing || state.summarizing.contains(meeting.id))
                }
                if let status = state.transcribing[meeting.id] {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                } else if state.summarizing.contains(meeting.id) {
                    ProgressView().controlSize(.small)
                    Text("Writing notes…").foregroundStyle(.secondary)
                }
                Spacer()
                if let summary = meeting.summary {
                    CopyButton { summary }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let error = meeting.summaryError {
                        Label(Summarizer.displayError(error), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    if let summary = meeting.summary {
                        MarkdownView(markdown: summary)
                    } else if meeting.summaryError == nil && !state.summarizing.contains(meeting.id) && !isTranscribing {
                        Text(meeting.segments.isEmpty
                             ? (state.store.audioURL(for: meeting) != nil
                                ? "Nothing was transcribed live. Click “Transcribe from recording” to transcribe the saved audio."
                                : "Nothing was transcribed.")
                             : "No notes yet.")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .textSelection(.enabled)
            }
        }
    }

    private var transcript: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(meeting.segments.count) lines").foregroundStyle(.secondary)
                Spacer()
                CopyButton { meeting.segments.formatted(myName: state.settings.myName) }
                    .disabled(meeting.segments.isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(meeting.segments) { segment in
                        SegmentRow(segment: segment, myName: state.settings.myName)
                    }
                }
                .padding()
                .textSelection(.enabled)
            }
        }
    }
}

/// Copies text to the clipboard and shows "Copied" for a moment.
struct CopyButton: View {
    var title = "Copy"
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc")
        }
    }
}

/// Small Markdown renderer for LLM notes: headings, bullet/numbered lists, paragraphs, inline styles.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                block
            }
        }
    }

    private var blocks: [AnyView] {
        markdown.components(separatedBy: "\n").compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let indent = CGFloat(rawLine.prefix { $0 == " " }.count / 2) * 16
            if line.isEmpty { return AnyView(Spacer().frame(height: 2)) }
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                let font: Font = level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline
                return AnyView(inline(text).font(font).padding(.top, 6))
            }
            if line == "---" || line == "***" { return AnyView(Divider()) }
            for marker in ["- [ ] ", "- [x] ", "- ", "* ", "• "] where line.hasPrefix(marker) {
                let bullet = marker.contains("[x]") ? "☑" : marker.contains("[ ]") ? "☐" : "•"
                return AnyView(HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(bullet).foregroundStyle(.secondary)
                    inline(String(line.dropFirst(marker.count)))
                }.padding(.leading, indent))
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty {
                return AnyView(HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line[...dot]).foregroundStyle(.secondary).monospacedDigit()
                    inline(line[line.index(after: dot)...].trimmingCharacters(in: .whitespaces))
                }.padding(.leading, indent))
            }
            return AnyView(inline(line))
        }
    }

    private func inline(_ text: String) -> Text {
        let attributed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        return Text(attributed)
    }
}
