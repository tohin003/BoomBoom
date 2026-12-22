import SwiftUI

extension EnvironmentValues {
    /// Whether any part of the window can be seen. False while a watched window (`watchesOnScreen`) is closed,
    /// minimised, on a Space that is not shown or covered whole, not yet shown at all, or hidden with the app
    /// (`WindowSight`): the views that follow the clock or move by themselves then stop, and catch up the moment
    /// the window can be seen again. True where nothing watches (the iPhone).
    @Entry public var isOnScreen = true
}

#if os(macOS)
import AppKit

extension View {
    /// Watches the window this view is in and tells every view inside it whether the window can be seen
    /// (`isOnScreen`); while it cannot, nothing inside it animates on a change either. Put it once, at the root of a
    /// window's content. Until the view is in a window that can be seen, it counts as unseen.
    public func watchesOnScreen() -> some View {
        modifier(OnScreenWatch())
    }
}

/// For test runs on a Mac someone is using, which keep the test windows behind their work: an open window counts as
/// seen even when others cover it whole. Only the Mac's diagnostics set it (`-BoomVideoAssumeVisible 1`).
@MainActor public var countsCoveredWindowsAsSeen = false

private struct OnScreenWatch: ViewModifier {
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        let isOnScreen = isOnScreen
        content
            .transaction { transaction in
                // A change nobody can see (the next song's title, its colours) lands at once instead of animating.
                if !isOnScreen {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .environment(\.isOnScreen, isOnScreen)
            .background(OnScreenReader { self.isOnScreen = $0 })
    }
}

/// When a watched window counts as seen.
public enum WindowSight {
    /// Open and at least in part on screen, and not hidden with the app: a window that stays up when the app hides
    /// (`canHide` false, as the notch's island) is still seen then.
    public static func isSeen(isOpen: Bool, isUncovered: Bool, appIsHidden: Bool, hidesWithApp: Bool) -> Bool {
        isOpen && isUncovered && !(appIsHidden && hidesWithApp)
    }
}

/// Says whether its window can be seen, each time that may have changed.
private struct OnScreenReader: NSViewRepresentable {
    let report: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.report = report
    }

    final class ReaderView: NSView {
        var report: (@MainActor (Bool) -> Void)?
        private var observers: [any NSObjectProtocol] = []
        private var opened: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            opened = nil
            if let window {
                // Now and then macOS stores a picture of the window for the next launch: seconds of work. The app never uses it.
                window.disableSnapshotRestoration()
                let center = NotificationCenter.default
                for (name, object) in [
                    (NSWindow.didChangeOcclusionStateNotification, window as AnyObject),
                    (NSApplication.didHideNotification, NSApp), (NSApplication.didUnhideNotification, NSApp),
                ] {
                    observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.check() }
                    })
                }
                // Closed, and opened again: the window is kept, and one opened again behind others changes no
                // occlusion.
                opened = window.observe(\.isVisible) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.check() }
                }
            }
            // Not during the view update that moved it here.
            Task { @MainActor [weak self] in self?.check() }
        }

        private func check() {
            let isOnScreen = window.map {
                WindowSight.isSeen(
                    isOpen: $0.isVisible,
                    isUncovered: $0.occlusionState.contains(.visible) || countsCoveredWindowsAsSeen,
                    appIsHidden: NSApp.isHidden, hidesWithApp: $0.canHide)
            } ?? false
            if UserDefaults.standard.bool(forKey: "BoomTrace") {
                print("BOOM window seen=\(isOnScreen) open=\(window?.isVisible == true) hidden=\(NSApp.isHidden) "
                    + "occlusionVisible=\(window?.occlusionState.contains(.visible) == true) "
                    + "window=\(window.map { $0.identifier?.rawValue ?? "\(type(of: $0))" } ?? "-")")
            }
            report?(isOnScreen)
        }
    }
}
#endif
