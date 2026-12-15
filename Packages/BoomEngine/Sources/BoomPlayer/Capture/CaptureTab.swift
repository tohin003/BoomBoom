import Foundation

/// What the capture broker needs of the hidden tab. `HiddenBrowser` is the real one; tests put a stand-in in its
/// place to feed the broker the tab's events and read back what it asks of the page.
@MainActor
protocol CaptureTab: AnyObject {
    var phase: HiddenBrowser.TabPhase { get }
    var pageLoadedAt: Date? { get }
    var isSignedIn: Bool { get }
    var activeProfileID: String { get }
    var onEvent: (@MainActor (TapEvent) -> Void)? { get set }
    var onPhaseChange: (@MainActor () -> Void)? { get set }
    @discardableResult func call(_ expression: String) async -> Any?
    func open(_ url: URL)
    func reload()
    func setHeldAwake(_ held: Bool)
}

extension HiddenBrowser: CaptureTab {}
