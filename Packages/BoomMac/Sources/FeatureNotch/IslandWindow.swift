import AppKit
import BoomPlayer
import SwiftUI

/// What the island's view draws: whether it is open, and where the notch is inside the panel.
@MainActor
@Observable
final class IslandState {
    var isOpen = false
    /// The panel's size, and the notch inside it (top-down coordinates).
    var panelSize: CGSize
    var notch: CGRect

    init(notchSize: CGSize) {
        panelSize = notchSize
        notch = CGRect(origin: .zero, size: notchSize)
    }
}

/// A borderless panel that never activates the app. It takes the keyboard only while open, for Escape.
final class IslandPanel: NSPanel {
    var acceptsKeyboard = false
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// The panel's content. The notch itself is a button: a click opens the island, a second click closes it. While
/// the island is open the rest of it is the SwiftUI view underneath.
final class IslandContainer: NSView {
    var notchRect = CGRect.zero
    var isOpen = false
    var onToggle: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        return !isOpen || notchRect.contains(local) ? self : super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    // VoiceOver: collapsed, the notch is one button; open, the island's own controls speak for themselves.
    override func isAccessibilityElement() -> Bool { !isOpen }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "Now playing" }
    override func accessibilityHelp() -> String? { "Shows the player" }
    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }
}

/// Whether the island is open. A closing is named, so the end of one that an opening overtook changes nothing.
enum IslandPhase: Equatable {
    case collapsed
    case open
    case closing(UUID)

    enum Move: Equatable {
        case open
        /// Starts a closing, named by the id.
        case close(UUID)
        /// The named closing has had its time.
        case closed(UUID)
    }

    /// The phase after `move`, or nil when the move changes nothing.
    func after(_ move: Move) -> IslandPhase? {
        switch (self, move) {
        case (.collapsed, .open), (.closing, .open): .open
        case (.open, .close(let closing)): .closing(closing)
        case (.closing(let current), .closed(let closing)) where current == closing: .collapsed
        default: nil
        }
    }
}

/// The island: a panel exactly over the notch while collapsed (so it never takes a click beside the notch), grown
/// to the island's frame while open. Opening makes it key without activating the app, so Escape reaches it;
/// closing hands the keyboard back.
@MainActor
final class IslandWindow {
    let panel: IslandPanel
    var onOpenChange: ((Bool) -> Void)?
    var onHover: ((Bool) -> Void)?

    let geometry: NotchGeometry
    private let container: IslandContainer
    private let state: IslandState
    private var phase = IslandPhase.collapsed
    private var monitors: [Any] = []
    /// How long the island takes to fold up.
    private static let closingTime = 0.36

    init(geometry: NotchGeometry, model: NotchModel, services: AppServices, openApp: @escaping @MainActor () -> Void) {
        self.geometry = geometry
        state = IslandState(notchSize: geometry.notch.size)
        panel = IslandPanel(
            contentRect: geometry.collapsedIslandFrame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = NotchLevel.island
        panel.collectionBehavior = NotchLevel.everySpace
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        container = IslandContainer(frame: CGRect(origin: .zero, size: geometry.notch.size))
        container.notchRect = container.bounds
        let host = NSHostingView(rootView: IslandView(
            state: state, model: model, services: services, openApp: openApp,
            close: { [weak self] in self?.close() }))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container

        container.onToggle = { [weak self] in self?.toggle() }
        container.onHover = { [weak self] in self?.onHover?($0) }
        panel.onCancel = { [weak self] in self?.close() }
        place(geometry.collapsedIslandFrame)
    }

    /// The panel's place now.
    var frame: CGRect { phase == .collapsed ? geometry.collapsedIslandFrame : geometry.islandFrame() }

    func show() {
        panel.orderFrontRegardless()
    }

    func toggle() {
        phase == .open ? close() : open()
    }

    func open() {
        guard let next = phase.after(.open) else { return }
        phase = next
        place(frame)
        container.isOpen = true
        panel.acceptsKeyboard = true
        panel.makeKey()
        watchOutsideClicks()
        onOpenChange?(true)
        reportPointer()
        // The panel has grown around the collapsed shape; the shape grows on the next turn, from where it is.
        Task { @MainActor in
            guard self.phase == .open else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0.26)) { self.state.isOpen = true }
        }
    }

    func close() {
        let closing = UUID()
        guard let next = phase.after(.close(closing)) else { return }
        phase = next
        stopWatchingClicks()
        container.isOpen = false
        panel.acceptsKeyboard = false
        withAnimation(.spring(duration: Self.closingTime, bounce: 0)) { state.isOpen = false }
        // Timed, not told by the animation: the light waits for this, so it may not depend on what is drawn.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.closingTime + 0.05))
            self?.finishClosing(closing)
        }
    }

    func tearDown() {
        stopWatchingClicks()
        phase = .collapsed
        panel.orderOut(nil)
        panel.close()
    }

    private func finishClosing(_ closing: UUID) {
        guard let next = phase.after(.closed(closing)) else { return }
        phase = next
        place(frame)
        reportPointer()
        // Ordering the key panel out gives the keyboard back to the app the listener was in; then it comes back
        // over the notch, not key.
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        onOpenChange?(false)
    }

    /// Says whether the pointer is over the panel, after it grew or shrank. Its tracking area moves with it but sends
    /// nothing for a pointer it now holds or has lost, so the last entered or exited may no longer be true.
    private func reportPointer() {
        onHover?(NSMouseInRect(NSEvent.mouseLocation, panel.frame, false))
    }

    /// Moves the panel to `frame` and tells the view where the notch is inside it.
    private func place(_ requested: CGRect) {
        panel.setFrame(requested, display: false)
        let frame = panel.frame
        let notch = CGRect(
            x: geometry.notch.minX - frame.minX, y: frame.maxY - geometry.notch.maxY,
            width: geometry.notch.width, height: geometry.notch.height)
        state.panelSize = frame.size
        state.notch = notch
        container.notchRect = CGRect(
            x: notch.minX, y: frame.height - notch.maxY, width: notch.width, height: notch.height)
    }

    /// While open: a click anywhere else, in another app or in another window of this one, closes the island.
    private func watchOutsideClicks() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.close() }
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func stopWatchingClicks() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}
