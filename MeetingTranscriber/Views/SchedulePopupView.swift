import SwiftUI

/// Compact floating top-right card: either asking to confirm a scheduled recording,
/// or showing live elapsed time + manual stop / cancel auto-stop controls.
struct SchedulePopupView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Group {
            if let pending = state.pendingSchedule {
                PendingScheduleCard(pending: pending)
            } else if let session = state.recording, state.showRecordingPopup {
                ScheduledRecordingHUD(session: session)
            }
        }
        .padding(14)
        .frame(width: 328)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 6)
    }
}

private struct PendingScheduleCard: View {
    @Environment(AppState.self) private var state
    let pending: AppState.PendingSchedule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "calendar.badge.clock")
                    .font(.title3)
                    .foregroundStyle(.red)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(pending.schedule.name)
                            .font(.headline)
                            .lineLimit(1)
                        if pending.isPreview {
                            Text("Preview")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Text("\(pending.occurrence.start.formatted(date: .omitted, time: .shortened)) – \(pending.occurrence.end.formatted(date: .omitted, time: .shortened))")
                        if let place = pending.matchedPlaceName {
                            Text("·")
                            Label(place, systemImage: "mappin.circle.fill")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    state.dismissPendingSchedule()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help("Skip this meeting")
            }

            HStack(spacing: 8) {
                ProfilePicker(
                    selection: Binding(
                        get: { state.pendingSchedule?.profileID },
                        set: { state.pendingSchedule?.profileID = $0 }
                    ),
                    automaticLabel: "Auto profile"
                )
                .controlSize(.small)

                Text(pending.schedule.audioMode.shortLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.7), in: Capsule())
            }

            Toggle(isOn: Binding(
                get: { state.pendingSchedule?.autoStop ?? false },
                set: { state.pendingSchedule?.autoStop = $0 }
            )) {
                Text("Auto-stop at \(pending.occurrence.end.formatted(date: .omitted, time: .shortened))")
                    .font(.callout)
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            HStack(spacing: 8) {
                Button {
                    state.confirmPendingSchedule()
                } label: {
                    Label("Record", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.regular)

                Button("Skip") {
                    state.dismissPendingSchedule()
                }
                .controlSize(.regular)
            }
        }
    }
}

private struct ScheduledRecordingHUD: View {
    @Environment(AppState.self) private var state
    let session: RecordingSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PulsingDot()
                    VStack(alignment: .leading, spacing: 1) {
                        Text(session.phase == .stopping ? "Finishing…" : session.record.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(statusSubtitle(now: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(session.record.duration.durationString)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        state.hideRecordingPopup()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("Hide popup (recording continues in menu bar)")
                }

                HStack(spacing: 6) {
                    Button {
                        Task { await state.stopRecording() }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(session.phase != .recording)

                    if let autoStop = state.autoStop {
                        if !autoStop.isCancelled {
                            Button("+5m") {
                                state.extendAutoStop(minutes: 5)
                            }
                            .controlSize(.small)
                            .help("Delay auto-stop by 5 minutes")

                            Button {
                                state.cancelAutoStop()
                            } label: {
                                Label("Keep going", systemImage: "clock.badge.xmark")
                            }
                            .controlSize(.small)
                            .help("Cancel auto-stop for this recording")
                        } else if autoStop.stopAt > context.date {
                            Button {
                                state.restoreAutoStop()
                            } label: {
                                Label("Auto-stop at \(autoStop.stopAt.formatted(date: .omitted, time: .shortened))", systemImage: "clock.arrow.circlepath")
                            }
                            .controlSize(.small)
                            .help("Turn auto-stop back on for this recording")
                        }
                    }

                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func statusSubtitle(now: Date) -> String {
        guard let autoStop = state.autoStop else {
            return "Recording · stop manually"
        }
        if autoStop.isCancelled {
            return "Auto-stop off · stop manually"
        }
        let remaining = max(0, Int(autoStop.stopAt.timeIntervalSince(now).rounded(.up)))
        let timeStr = autoStop.stopAt.formatted(date: .omitted, time: .shortened)
        return "Auto-stops at \(timeStr) (in \(TimeInterval(remaining).durationString))"
    }
}
