import AppKit
import CoreLocation
import SwiftUI

/// Manage recurring time + location recording rules and saved places (e.g. Office).
struct SchedulesSettings: View {
    @Environment(AppState.self) private var state

    private enum Selection: Hashable {
        case schedule(UUID)
        case place(UUID)
    }

    @State private var selection: Selection?

    var body: some View {
        @Bindable var settings = state.settings
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    Section("Schedules") {
                        if settings.schedules.isEmpty {
                            Text("No schedules yet")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        ForEach(settings.schedules) { schedule in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(schedule.isEnabled ? Color.green : Color.secondary.opacity(0.35))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(schedule.name.isEmpty ? "Untitled schedule" : schedule.name)
                                        .foregroundStyle(schedule.isEnabled ? .primary : .secondary)
                                        .lineLimit(1)
                                    Text(schedule.summary(placeName: settings.place(id: schedule.placeID)?.name))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .tag(Selection.schedule(schedule.id))
                        }
                    }

                    Section("Places") {
                        if settings.places.isEmpty {
                            Text("No saved places")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        ForEach(settings.places) { place in
                            let matched = state.locationMonitor.matchStatus(for: place).isMatched
                            HStack(spacing: 6) {
                                Image(systemName: "mappin.circle.fill")
                                    .foregroundStyle(matched ? .green : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(place.name.isEmpty ? "Untitled place" : place.name)
                                        .lineLimit(1)
                                    Text(place.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .tag(Selection.place(place.id))
                        }
                    }
                }

                Text("Triggers automatically when both time and place match.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)

                Divider()

                HStack(spacing: 8) {
                    Menu {
                        Button("New schedule") { addSchedule() }
                        Button("New place") { addPlace() }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Add a schedule or place")

                    Button {
                        deleteSelected()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(selection == nil)
                    .help("Delete selected item")

                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(minWidth: 195, idealWidth: 215, maxWidth: 260)

            detailPane
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selection == nil {
                if let first = settings.schedules.first {
                    selection = .schedule(first.id)
                } else if let firstPlace = settings.places.first {
                    selection = .place(firstPlace.id)
                }
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        @Bindable var settings = state.settings
        switch selection {
        case let .schedule(id):
            if let index = settings.schedules.firstIndex(where: { $0.id == id }) {
                ScheduleEditor(
                    schedule: $settings.schedules[index],
                    onAddPlace: { addPlace(assignToScheduleID: id) }
                )
                .id(id)
            } else {
                emptyState
            }
        case let .place(id):
            if let index = settings.places.firstIndex(where: { $0.id == id }) {
                PlaceEditor(place: $settings.places[index])
                    .id(id)
            } else {
                emptyState
            }
        case nil:
            emptyState
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Scheduled recordings", systemImage: "calendar.badge.clock")
        } description: {
            Text("Set a place like your office and a time window (e.g. 9:15–9:30) to auto-record or pop up a quick confirmation.")
        } actions: {
            HStack {
                Button("Add place") { addPlace() }
                Button("Add schedule") { addSchedule() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func addSchedule() {
        let defaultPlaceID = state.settings.places.first?.id
        let standupProfileID = state.settings.profiles.first {
            $0.name.localizedCaseInsensitiveContains("standup")
        }?.id
        let schedule = ScheduledRecording(
            name: "Office standup",
            placeID: defaultPlaceID,
            profileID: standupProfileID
        )
        state.settings.schedules.append(schedule)
        selection = .schedule(schedule.id)
        state.scheduleMonitor.checkNow()
    }

    private func addPlace(assignToScheduleID scheduleID: UUID? = nil) {
        let name = state.settings.places.isEmpty ? "Office" : "Place \(state.settings.places.count + 1)"
        let place = SavedPlace(name: name)
        state.settings.places.append(place)
        if let scheduleID, let idx = state.settings.schedules.firstIndex(where: { $0.id == scheduleID }) {
            state.settings.schedules[idx].placeID = place.id
        }
        selection = .place(place.id)
    }

    private func deleteSelected() {
        switch selection {
        case let .schedule(id):
            state.settings.schedules.removeAll { $0.id == id }
            selection = state.settings.schedules.first.map { .schedule($0.id) }
                ?? state.settings.places.first.map { .place($0.id) }
        case let .place(id):
            state.settings.places.removeAll { $0.id == id }
            for idx in state.settings.schedules.indices where state.settings.schedules[idx].placeID == id {
                state.settings.schedules[idx].placeID = nil
            }
            selection = state.settings.places.first.map { .place($0.id) }
                ?? state.settings.schedules.first.map { .schedule($0.id) }
        case nil:
            break
        }
    }
}

private struct ScheduleEditor: View {
    @Environment(AppState.self) private var state
    @Binding var schedule: ScheduledRecording
    var onAddPlace: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle("Enabled", isOn: $schedule.isEnabled)
                TextField("Name", text: $schedule.name, prompt: Text("Office standup"))
            }

            Section {
                HStack(spacing: 4) {
                    ForEach(TimeWindow.orderedDays, id: \.weekday) { day in
                        let on = schedule.timeWindow.weekdays.contains(day.weekday)
                        Button(day.short) {
                            if on {
                                schedule.timeWindow.weekdays.remove(day.weekday)
                            } else {
                                schedule.timeWindow.weekdays.insert(day.weekday)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? .accentColor : nil)
                        .foregroundStyle(on ? Color.accentColor : .secondary)
                    }
                }
                DatePicker("From", selection: minutesBinding(\.start), displayedComponents: .hourAndMinute)
                DatePicker("To", selection: minutesBinding(\.end), displayedComponents: .hourAndMinute)
                if schedule.timeWindow.start == schedule.timeWindow.end {
                    Label("Start and end time must be different.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Time")
            }

            Section {
                HStack {
                    Picker("Only at place", selection: $schedule.placeID) {
                        Text("Anywhere").tag(UUID?.none)
                        if !state.settings.places.isEmpty {
                            Divider()
                            ForEach(state.settings.places) { place in
                                Text(place.name.isEmpty ? "Untitled place" : place.name)
                                    .tag(UUID?.some(place.id))
                            }
                        }
                    }
                    Button("Add place…") { onAddPlace() }
                }

                if let place = state.settings.place(id: schedule.placeID) {
                    let status = state.locationMonitor.matchStatus(for: place)
                    Label(status.description, systemImage: status.isMatched ? "checkmark.circle.fill" : "mappin.circle")
                        .font(.caption)
                        .foregroundStyle(status.isMatched ? .green : .secondary)
                }
            } header: {
                Text("Location")
            } footer: {
                Text("When a place is chosen, this schedule only triggers while your Mac is at that location (or on its Wi-Fi).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("When it starts", selection: $schedule.triggerMode) {
                    ForEach(ScheduleTriggerMode.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Auto-stop at end time", isOn: $schedule.autoStop)
            } header: {
                Text("Behavior")
            } footer: {
                Text("While recording, you can always stop early, extend by 5 minutes, or cancel auto-stop for that instance from the top-right popup or menu bar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Profile", selection: $schedule.profileID) {
                    Text("Auto profile").tag(UUID?.none)
                    Divider()
                    ForEach(state.settings.profiles) { profile in
                        Text(profile.name).tag(UUID?.some(profile.id))
                    }
                }
                Picker("Audio", selection: $schedule.audioMode) {
                    ForEach(ScheduleAudioMode.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Recording")
            } footer: {
                Text("Use “In-person” for room meetings so everyone speaking into your mic is separated into Speaker 1, Speaker 2… instead of all labelled as you.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button {
                        state.previewSchedulePopup(schedule)
                    } label: {
                        Label("Preview top-right popup", systemImage: "macwindow.on.rectangle")
                    }
                    .disabled(state.isRecording)
                    Spacer()
                    if state.isRecording {
                        Text("Stop current recording to preview")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func minutesBinding(_ keyPath: WritableKeyPath<TimeWindow, Int>) -> Binding<Date> {
        Binding(
            get: {
                let minutes = schedule.timeWindow[keyPath: keyPath]
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                schedule.timeWindow[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}

private struct PlaceEditor: View {
    @Environment(AppState.self) private var state
    @Binding var place: SavedPlace

    @State private var searchQuery = ""
    @State private var isSearching = false
    @State private var isLocating = false
    @State private var feedbackError: String?

    private static let radiusChoices: [(Double, String)] = [
        (100, "100 m"),
        (200, "200 m"),
        (300, "300 m"),
        (500, "500 m"),
        (1000, "1 km"),
    ]

    var body: some View {
        let match = state.locationMonitor.matchStatus(for: place)
        Form {
            Section {
                TextField("Name", text: $place.name, prompt: Text("Office"))
            }

            Section {
                HStack {
                    TextField("Address or place", text: $searchQuery, prompt: Text("Search street, building or city…"))
                        .onSubmit { searchAddress() }
                    Button("Search") { searchAddress() }
                        .disabled(searchQuery.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                }

                HStack {
                    Button {
                        useCurrentLocation()
                    } label: {
                        Label("Use current location", systemImage: "location.fill")
                    }
                    .disabled(isLocating)

                    if isLocating || isSearching {
                        ProgressView().controlSize(.small)
                    }

                    Spacer()

                    if place.hasCoordinates {
                        Button("Clear") {
                            place.latitude = nil
                            place.longitude = nil
                            place.address = ""
                        }
                        .foregroundStyle(.secondary)
                    }
                }

                if let lat = place.latitude, let lon = place.longitude {
                    VStack(alignment: .leading, spacing: 2) {
                        if !place.address.isEmpty {
                            Text(place.address)
                        }
                        Text(String(format: "%.5f, %.5f", lat, lon))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Picker("Radius", selection: $place.radiusMeters) {
                        ForEach(Self.radiusChoices, id: \.0) { meters, label in
                            Text(label).tag(meters)
                        }
                    }
                }

                if let feedbackError {
                    Label(feedbackError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Location")
            } footer: {
                Text("Search your office address or click “Use current location” while you're there. 200 m works well for Wi-Fi positioning on a Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    TextField("Wi-Fi network (SSID)", text: $place.wifiSSID, prompt: Text("OfficeWiFi"))
                    Button("Use current Wi-Fi") { useCurrentWiFi() }
                }
            } header: {
                Text("Wi-Fi network (optional)")
            } footer: {
                Text("If set, being connected to this Wi-Fi matches the place right away — useful indoors if GPS/Wi-Fi location is imprecise.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Live check") {
                HStack {
                    Label(match.description, systemImage: match.isMatched ? "checkmark.circle.fill" : "mappin.circle")
                        .foregroundStyle(match.isMatched ? .green : .secondary)
                    Spacer()
                    Button("Check now") {
                        Task {
                            feedbackError = nil
                            _ = await state.locationMonitor.fetchCurrentLocation()
                        }
                    }
                    .disabled(state.locationMonitor.isFetching)
                }
                if state.locationMonitor.isDeniedOrRestricted {
                    Button("Open Location Services settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if searchQuery.isEmpty && !place.address.isEmpty {
                searchQuery = place.address
            }
        }
    }

    private func searchAddress() {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        feedbackError = nil
        isSearching = true
        Task {
            defer { isSearching = false }
            do {
                let result = try await state.locationMonitor.searchAddress(query)
                place.latitude = result.latitude
                place.longitude = result.longitude
                place.address = result.address
                if place.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    place.name = result.name
                }
                state.scheduleMonitor.checkNow()
            } catch {
                feedbackError = error.localizedDescription
            }
        }
    }

    private func useCurrentLocation() {
        feedbackError = nil
        isLocating = true
        Task {
            defer { isLocating = false }
            guard let loc = await state.locationMonitor.fetchCurrentLocation() else {
                feedbackError = state.locationMonitor.lastError
                    ?? "Could not get your current location. Check Location Services in System Settings."
                return
            }
            place.latitude = loc.coordinate.latitude
            place.longitude = loc.coordinate.longitude
            if let address = await state.locationMonitor.reverseGeocode(loc) {
                place.address = address
                searchQuery = address
            }
            state.scheduleMonitor.checkNow()
        }
    }

    private func useCurrentWiFi() {
        feedbackError = nil
        state.locationMonitor.refreshAuthorizationStatus()
        if !state.locationMonitor.isAuthorized {
            state.locationMonitor.requestAuthorization()
        }
        if let ssid = state.locationMonitor.currentWiFiSSID(), !ssid.isEmpty {
            place.wifiSSID = ssid
            state.scheduleMonitor.checkNow()
        } else {
            feedbackError = state.locationMonitor.isAuthorized
                ? "Not connected to a Wi-Fi network."
                : "Allow Location access for Meeting Transcriber so macOS can read your Wi-Fi network name."
        }
    }
}
