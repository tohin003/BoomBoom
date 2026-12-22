import AppKit
import os

enum NotchLog {
    static let logger = Logger(subsystem: "io.github.tohin003.BoomBoom", category: "notch")
}

/// One window as it should be, or as the window server says it is.
struct WindowFacts: Equatable {
    /// Ordered in, and on the Space on screen now.
    var isOnScreen = true
    /// In AppKit's coordinates.
    var frame: CGRect
    var level: Int

    /// What is wrong with a window seen like this (nil: there is none), in words for the log. Nil when all is well.
    static func fault(seen: WindowFacts?, wanted: WindowFacts) -> String? {
        guard let seen else { return "is gone" }
        if seen.isOnScreen != wanted.isOnScreen { return "is not on screen" }
        if seen.frame != wanted.frame { return "is at \(seen.frame), not at \(wanted.frame)" }
        if seen.level != wanted.level { return "is on level \(seen.level), not \(wanted.level)" }
        return nil
    }
}

extension WindowFacts {
    /// The window server's word on `window`: what AppKit believes can differ from what is on the glass.
    @MainActor init?(of window: NSWindow) {
        guard window.windowNumber > 0, let primary = NSScreen.screens.first,
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(window.windowNumber))
                as? [[String: Any]])?.first,
              let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                .flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) })
        else { return nil }
        isOnScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
        // The window server counts from the primary screen's top left corner down.
        frame = CGRect(x: bounds.minX, y: primary.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
        level = info[kCGWindowLayer as String] as? Int ?? 0
    }
}
