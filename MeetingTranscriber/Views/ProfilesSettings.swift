import SwiftUI

/// List of meeting profiles + editor for the selected one.
struct ProfilesSettings: View {
    @Environment(AppState.self) private var state
    @State private var selection: UUID?

    var body: some View {
        @Bindable var settings = state.settings
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(settings.profiles) { profile in
                        VStack(alignment: .leading) {
                            Text(profile.name)
                            Text(profile.rulesSummary)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(profile.id)
                    }
                    .onMove { settings.profiles.move(fromOffsets: $0, toOffset: $1) }
                }
                Text("The first profile that matches a call is used. Drag to change the order.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                Divider()
                HStack {
                    Button {
                        let profile = Profile(name: "New profile", instructions: "## Summary\n- \n## Action items\n- ")
                        // New profiles go above the catch-all last profile, so they can match first.
                        settings.profiles.insert(profile, at: max(0, settings.profiles.count - 1))
                        selection = profile.id
                    } label: { Image(systemName: "plus") }
                    Button {
                        settings.profiles.removeAll { $0.id == selection }
                        selection = settings.profiles.first?.id
                    } label: { Image(systemName: "minus") }
                    .disabled(selection == nil || settings.profiles.count <= 1)
                    Button { move(by: -1) } label: { Image(systemName: "chevron.up") }
                        .disabled(!canMove(by: -1)).help("Move up (higher priority)")
                    Button { move(by: 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(!canMove(by: 1)).help("Move down")
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(minWidth: 170, idealWidth: 190, maxWidth: 240)

            if let index = settings.profiles.firstIndex(where: { $0.id == selection }) {
                ProfileEditor(profile: $settings.profiles[index])
                    .id(settings.profiles[index].id)
            } else {
                ContentUnavailableView("Select a profile", systemImage: "person.crop.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { selection = selection ?? settings.profiles.first?.id }
    }

    private func canMove(by offset: Int) -> Bool {
        guard let index = state.settings.profiles.firstIndex(where: { $0.id == selection }) else { return false }
        return state.settings.profiles.indices.contains(index + offset)
    }

    private func move(by offset: Int) {
        guard canMove(by: offset), let index = state.settings.profiles.firstIndex(where: { $0.id == selection }) else { return }
        state.settings.profiles.swapAt(index, index + offset)
    }
}

private struct ProfileEditor: View {
    @Binding var profile: Profile

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $profile.name)
                Picker("When this call is detected", selection: $profile.startMode) {
                    ForEach(StartMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Save audio recording", isOn: $profile.saveAudio)
            }

            Section {
                ForEach(MeetingApp.allCases.filter { $0 != .other }) { app in
                    Toggle(app.displayName, isOn: Binding(
                        get: { profile.apps.contains(app) },
                        set: { on in if on { profile.apps.insert(app) } else { profile.apps.remove(app) } }
                    ))
                }
            } header: {
                Text("Apps")
            } footer: {
                Text("None selected = any app.").font(.caption).foregroundStyle(.secondary)
            }

            TimeWindowSection(timeWindow: $profile.timeWindow)

            Section {
                ListField(label: "Meeting IDs / links", values: $profile.meetingIDs, prompt: "123 456 7890")
                ListField(label: "Title contains", values: $profile.titleKeywords, prompt: "Daily, Standup")
                ListField(label: "Participant contains", values: $profile.participantKeywords, prompt: "Alex, @example.com")
            } header: {
                Text("Only for specific meetings (optional)")
            } footer: {
                Text("Comma-separated. If you fill any of these, the profile is only used when one matches. Meeting IDs come from the Zoom/Teams link in your calendar event. Titles and participants come from the calendar event or the call window.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                TextEditor(text: $profile.instructions)
                    .font(.body.monospaced())
                    .frame(minHeight: 180)
            } header: {
                Text("What should the notes contain?")
            } footer: {
                Text("Plain instructions for the AI. “Me/my” means you. Example: “Only list what I will work on today, per project.”")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ListField(label: "Words", values: $profile.vocabulary, prompt: "SwiftUI, Kubernetes, Alex")
            } header: {
                Text("Vocabulary for transcription")
            } footer: {
                Text("Names, projects and jargon. Helps Soniox spell them correctly.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 380)
    }
}

/// Edits a [String] as one comma-separated text field.
private struct ListField: View {
    let label: String
    @Binding var values: [String]
    let prompt: String
    @State private var text = ""

    var body: some View {
        TextField(label, text: $text, prompt: Text(prompt))
            .onAppear { text = values.joined(separator: ", ") }
            .onChange(of: text) { _, new in
                values = new.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
    }
}

/// "Only at certain times": days of the week + start/end time.
private struct TimeWindowSection: View {
    @Binding var timeWindow: TimeWindow?

    var body: some View {
        Section {
            Toggle("Only at certain times", isOn: Binding(
                get: { timeWindow != nil },
                set: { timeWindow = $0 ? TimeWindow() : nil }
            ))
            if let window = timeWindow {
                HStack(spacing: 4) {
                    ForEach(TimeWindow.orderedDays, id: \.weekday) { day in
                        let on = window.weekdays.contains(day.weekday)
                        Button(day.short) {
                            if on { timeWindow?.weekdays.remove(day.weekday) } else { timeWindow?.weekdays.insert(day.weekday) }
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? .accentColor : nil)
                        .foregroundStyle(on ? Color.accentColor : .secondary)
                    }
                }
                DatePicker("From", selection: minutesBinding(\.start), displayedComponents: .hourAndMinute)
                DatePicker("To", selection: minutesBinding(\.end), displayedComponents: .hourAndMinute)
            }
        } header: {
            Text("Time")
        } footer: {
            Text("Matches calls that start inside this window. Example: Zoom + Mon–Fri 9:00–10:00 = daily standup; put a plain “Zoom” profile below it for all other Zoom calls.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Edits "minutes after midnight" with a time picker.
    private func minutesBinding(_ keyPath: WritableKeyPath<TimeWindow, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minutes = timeWindow?[keyPath: keyPath] ?? 0
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                timeWindow?[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
