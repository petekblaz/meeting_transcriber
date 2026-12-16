import AppKit
import SwiftUI

/// Non-activating borderless floating panel anchored in the top-right corner of the active screen.
/// Used for scheduled meeting confirmation popups and compact auto-stop recording controls.
@MainActor
final class FloatingPopupController {
    private var panel: FloatingPanel?
    private var containerView: NSView?
    private var hostingController: NSHostingController<AnyView>?
    private var shouldBeVisible = false
    private let panelWidth: CGFloat = 328
    private let edgeInset: CGFloat = 14

    var isVisible: Bool { shouldBeVisible && panel?.isVisible == true }

    func show(rootView: some View) {
        shouldBeVisible = true
        let wrapped = AnyView(rootView)
        if let panel, let containerView {
            let wasVisible = panel.isVisible && panel.alphaValue > 0.05
            let hosting = attachHostingController(rootView: wrapped, to: containerView)
            resizeAndPosition(panel: panel, hosting: hosting, preserveUserPosition: wasVisible)
            if !wasVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }
            return
        }

        // Plain container decouples NSHostingController from NSWindow's automatic
        // content-size constraints, preventing recursive AppKit/SwiftUI layout loops.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 140))
        container.autoresizingMask = [.width, .height]

        let panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.contentView = container

        self.panel = panel
        self.containerView = container

        let hosting = attachHostingController(rootView: wrapped, to: container)
        resizeAndPosition(panel: panel, hosting: hosting, preserveUserPosition: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        shouldBeVisible = false
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, !self.shouldBeVisible else { return }
                panel.orderOut(nil)
                self.hostingController?.view.removeFromSuperview()
                self.hostingController = nil
            }
        })
    }

    func resizeToFit() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shouldBeVisible,
                  let panel = self.panel, let hosting = self.hostingController,
                  panel.isVisible else { return }
            self.resizeAndPosition(panel: panel, hosting: hosting, preserveUserPosition: true)
        }
    }

    private func attachHostingController(rootView: AnyView, to container: NSView) -> NSHostingController<AnyView> {
        hostingController?.view.removeFromSuperview()
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.view.translatesAutoresizingMaskIntoConstraints = true
        hosting.view.autoresizingMask = [.width, .height]
        hosting.view.frame = container.bounds
        container.addSubview(hosting.view)
        self.hostingController = hosting
        return hosting
    }

    private func resizeAndPosition(panel: NSPanel, hosting: NSHostingController<AnyView>, preserveUserPosition: Bool) {
        let fitting = hosting.sizeThatFits(in: NSSize(width: panelWidth, height: 600))
        let size = NSSize(width: panelWidth, height: max(90, ceil(fitting.height)))

        if preserveUserPosition {
            // Keep the top-right corner pinned where it currently is.
            let old = panel.frame
            let newOrigin = NSPoint(x: old.maxX - size.width, y: old.maxY - size.height)
            panel.setFrame(NSRect(origin: newOrigin, size: size), display: false)
            return
        }

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visible.maxX - size.width - edgeInset,
            y: visible.maxY - size.height - edgeInset
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
