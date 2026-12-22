#if os(macOS)
import SwiftUI

extension EnvironmentValues {
    /// The height of the player floating over the bottom of every page of the Mac window.
    @Entry var shellBarsHeight: CGFloat = 0
}

extension View {
    /// Keeps a page's content clear of the floating player: scroll views end above it.
    func reservesShellBars() -> some View {
        modifier(ShellBarsInset())
    }
}

private struct ShellBarsInset: ViewModifier {
    @Environment(\.shellBarsHeight) private var height

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: height).allowsHitTesting(false)
        }
    }
}
#endif
