import AppKit
import SwiftUI

/// The app lives in the menu bar. Its windows are plain AppKit windows, so they can be
/// opened from anywhere (menu, notifications). While a window is open, the app shows in the Dock.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()

    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    func showMain() {
        if mainWindow == nil {
            mainWindow = makeWindow(title: "Meetings", size: NSSize(width: 980, height: 640),
                                    root: MainWindowView().environment(AppState.shared), autosave: "MainWindow")
        }
        present(mainWindow)
    }

    func showSettings() {
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "Settings", size: NSSize(width: 720, height: 560),
                                        root: SettingsView().environment(AppState.shared), autosave: "SettingsWindow")
        }
        present(settingsWindow)
    }

    private func makeWindow(title: String, size: NSSize, root: some View, autosave: String) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName(autosave)
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async {
            let anyVisible = [self.mainWindow, self.settingsWindow].contains { $0?.isVisible == true }
            if !anyVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
