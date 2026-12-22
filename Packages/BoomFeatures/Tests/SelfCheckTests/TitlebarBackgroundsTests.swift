#if os(macOS)
import AppKit
import Testing
@testable import FeatureBrowse

@MainActor
@Test func fullScreenClearsOnlyTheTitleBarBackgrounds() throws {
    guard let kind = NSClassFromString("NSTitlebarBackgroundView") as? NSView.Type else {
        print("Skipped: this macOS has no NSTitlebarBackgroundView")
        return
    }
    let container = NSView()
    let first = kind.init(frame: .zero), ordinary = NSView()
    [first, ordinary].forEach(container.addSubview)
    let titlebar = FullScreenTitlebar()

    titlebar.clearBands(in: container)
    #expect(first.alphaValue == 0)
    #expect(ordinary.alphaValue == 1)

    let late = kind.init(frame: .zero)
    container.addSubview(late)
    titlebar.clearBands(in: container)
    #expect(late.alphaValue == 0)

    // AppKit gives the title bar its strength back, and moves a band into the split view.
    NSView().addSubview(first)
    first.alphaValue = 1
    #expect(first.alphaValue == 0)

    titlebar.giveBackBands()
    #expect(first.alphaValue == 1 && late.alphaValue == 1)
}

@MainActor
@Test func aPageBlursItsOwnRowsUnderTheTitleAgain() {
    let style = "titlebarBackgroundStyle"
    guard NSScrollView.instancesRespond(to: Selector(("setTitlebarBackgroundStyle:"))) else {
        print("Skipped: this macOS has no title bar style for a scroll view")
        return
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered,
                          defer: true)
    let column = NSView(), page = NSScrollView(), titlebar = FullScreenTitlebar()
    var drawn: Int? { page.value(forKey: style) as? Int }
    window.contentView?.addSubview(column)
    column.addSubview(page)

    page.setValue(2, forKey: style)
    titlebar.blurUnderTitle(in: column)
    #expect(drawn == 0)
    page.setValue(2, forKey: style)
    #expect(drawn == 0, "taken back each time AppKit changes it")

    window.titlebarAppearsTransparent = true
    page.setValue(2, forKey: style)
    #expect(drawn == 2, "a page at its top has nothing behind its buttons")

    titlebar.giveBackBands()
    window.titlebarAppearsTransparent = false
    page.setValue(2, forKey: style)
    #expect(drawn == 2, "left alone after full screen")
}
#endif
