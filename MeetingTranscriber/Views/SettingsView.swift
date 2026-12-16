import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ProfilesSettings().tabItem { Label("Profiles", systemImage: "person.crop.rectangle.stack") }
            SchedulesSettings().tabItem { Label("Schedules", systemImage: "calendar.badge.clock") }
            PermissionsSettings().tabItem { Label("Permissions", systemImage: "lock.shield") }
        }
        .frame(minWidth: 660, minHeight: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?
    @State private var inputDevices: [AudioInputDevice] = []

    var body: some View {
        @Bindable var settings = state.settings
        Form {
            Section("App") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if let launchError {
                    Text(launchError).font(.caption).foregroundStyle(.orange)
                }
            }
            Section("You") {
                TextField("Your name", text: $settings.myName, prompt: Text("Alex"))
                Text("Used in transcripts (“Alex (me)”) and to find your tasks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Transcription – Soniox") {
                SecureField("Soniox API key", text: $settings.sonioxKey)
                TextField("Languages", text: $settings.languageHints, prompt: Text("sl, en"))
                Text("Language codes, comma-separated. The first ones are the most likely.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Summaries – OpenRouter") {
                SecureField("OpenRouter API key", text: $settings.openRouterKey)
                TextField("Model", text: $settings.openRouterModel, prompt: Text(AppSettings.defaultModel))
                Picker("Write notes in", selection: $settings.summaryLanguage) {
                    ForEach(SummaryLanguage.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Recording") {
                HStack {
                    Picker("Microphone", selection: $settings.microphoneUID) {
                        Text(defaultMicLabel).tag("")
                        if !inputDevices.isEmpty {
                            Divider()
                            ForEach(inputDevices) { device in
                                Text(device.name).tag(device.uid)
                            }
                        }
                        if !settings.microphoneUID.isEmpty,
                           !inputDevices.contains(where: { $0.uid == settings.microphoneUID }) {
                            Divider()
                            Text("\(disconnectedMicLabel) (not connected)").tag(settings.microphoneUID)
                        }
                    }
                    Button {
                        refreshInputDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh microphone list")
                }
                .onChange(of: settings.microphoneUID) { _, newUID in
                    if let dev = inputDevices.first(where: { $0.uid == newUID }) {
                        settings.microphoneName = dev.name
                    } else if newUID.isEmpty {
                        settings.microphoneName = ""
                    }
                }
                if settings.echoCancellation && !settings.microphoneUID.isEmpty {
                    Text("Echo cancellation always uses the macOS default microphone.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Toggle("Detect calls automatically", isOn: Binding(
                    get: { settings.detectCalls }, set: { state.setDetection($0) }))
                Toggle("Stop when the call ends", isOn: $settings.autoStopWhenCallEnds)
                Toggle("Echo cancellation on my mic (turn on if you don't use headphones)", isOn: $settings.echoCancellation)
                Toggle("Record all system audio instead of only the call app", isOn: $settings.captureAllSystemAudio)
                HStack {
                    Text("Save meetings in")
                    Spacer()
                    Text(settings.outputFolderPath).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    Button("Choose…") { chooseFolder() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshInputDevices)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshInputDevices()
        }
    }

    private var defaultMicLabel: String {
        if let def = inputDevices.first(where: \.isDefault) {
            return "System default (\(def.name))"
        }
        return "System default"
    }

    private var disconnectedMicLabel: String {
        let name = state.settings.microphoneName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Saved microphone" : name
    }

    private func refreshInputDevices() {
        inputDevices = AudioSystem.inputDevices()
        if let selected = inputDevices.first(where: { $0.uid == state.settings.microphoneUID }),
           state.settings.microphoneName != selected.name {
            state.settings.microphoneName = selected.name
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = "Could not change login item: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = state.settings.outputFolder
        if panel.runModal() == .OK, let url = panel.url {
            state.settings.outputFolderPath = url.path
            state.outputFolderChanged()
        }
    }
}

private struct PermissionsSettings: View {
    @Environment(AppState.self) private var state
    @State private var calendarOK = false
    @State private var accessibilityOK = false

    var body: some View {
        @Bindable var settings = state.settings
        Form {
            Section {
                Text("Microphone and “System Audio Recording” are asked for the first time you record.")
                    .foregroundStyle(.secondary)
                Button("Open Privacy & Security settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
                }
            }
            Section("Calendar – recognise which meeting it is") {
                Toggle("Use my calendar", isOn: $settings.useCalendar)
                    .onChange(of: settings.useCalendar) { _, on in
                        if on { Task { calendarOK = await state.resolver.requestCalendarAccess() } }
                    }
                status(calendarOK, ok: "Calendar access granted", missing: "Calendar access not granted")
                Text("Matches the event happening now: its title, the Zoom meeting ID / Teams link inside it, and the attendees. Your work calendar must be added in the macOS Calendar app (Google, Exchange/Outlook…).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Accessibility – read the call window title (optional)") {
                status(accessibilityOK, ok: "Accessibility access granted", missing: "Accessibility access not granted")
                Button("Grant Accessibility access…") { MeetingContextResolver.requestAccessibility() }
                Text("Teams and browser calls show the meeting or person name in the window title. Zoom always says “Zoom Meeting”, so for Zoom use the calendar.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Location – place-based scheduled recordings (optional)") {
                status(state.locationMonitor.isAuthorized, ok: "Location access granted", missing: "Location access not granted")
                if state.locationMonitor.isDeniedOrRestricted {
                    Button("Open Location Services settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    }
                } else if !state.locationMonitor.isAuthorized {
                    Button("Grant Location access…") {
                        state.locationMonitor.requestAuthorization()
                    }
                }
                Text("Used to check whether your Mac is at a saved place (like your office) or on its Wi-Fi network when a scheduled meeting starts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        calendarOK = state.resolver.calendarAuthorized
        accessibilityOK = MeetingContextResolver.accessibilityTrusted
        state.locationMonitor.refreshAuthorizationStatus()
    }

    private func status(_ ok: Bool, ok okText: String, missing: String) -> some View {
        Label(ok ? okText : missing, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle")
            .foregroundStyle(ok ? .green : .secondary)
    }
}
