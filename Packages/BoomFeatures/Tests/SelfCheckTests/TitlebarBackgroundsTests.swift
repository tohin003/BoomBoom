#if os(macOS)
import AppKit
import Testing
@testable import FeatureBrowse

@MainActor
@Test func coverHidesOnlyTheTitleBarBackgrounds() throws {
    guard let kind = NSClassFromString("NSTitlebarBackgroundView") as? NSView.Type else {
        print("Skipped: this macOS has no NSTitlebarBackgroundView")
        return
    }
    let container = NSView()
    let first = kind.init(frame: .zero), already = kind.init(frame: .zero), ordinary = NSView()
    already.isHidden = true
    [first, already, ordinary].forEach(container.addSubview)
    let backgrounds = TitlebarBackgrounds()

    backgrounds.apply(covered: true, in: container)
    #expect(first.isHidden)
    #expect(!ordinary.isHidden)

    let late = kind.init(frame: .zero)
    container.addSubview(late)
    backgrounds.apply(covered: true, in: container)
    #expect(late.isHidden)

    backgrounds.apply(covered: false, in: container)
    #expect(!first.isHidden && !late.isHidden)
    #expect(already.isHidden)
}
#endif
