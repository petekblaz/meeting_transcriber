import AppKit
import SwiftUI

struct MeetingTranscriberApp: App {
    @State private var state = AppState.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environment(state)
        } label: {
            MenuBarIcon(state: state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Grey waveform when idle, a dot when a call is detected, red record icon while recording.
/// Keep this static: a ticking timer here makes MenuBarExtra re-render in a loop and freezes the app.
struct MenuBarIcon: View {
    let state: AppState

    var body: some View {
        if state.recording != nil {
            Image(nsImage: Self.redRecordIcon)
        } else if state.pendingCall != nil || state.pendingSchedule != nil {
            Image(systemName: "waveform.circle.fill")
        } else {
            Image(systemName: "waveform")
        }
    }

    static let redRecordIcon: NSImage = {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed]))
        let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = false
        return image
    }()
}
