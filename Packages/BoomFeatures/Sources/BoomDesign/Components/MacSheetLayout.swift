#if os(macOS)
import SwiftUI

/// A sheet laid out as the Mac lays out its own: the title at the top, the content, and the buttons along the
/// bottom, the default one last on the right. The sheet's own buttons say which answers Return (`.defaultAction`)
/// and which Escape (`.cancelAction`); `leading` holds a button that does something else, such as Delete, at the
/// bottom left.
///
///     MacSheetLayout("New Playlist") { Form { … }.formStyle(.grouped) } buttons: {
///         Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
///         Button("Create", action: create).keyboardShortcut(.defaultAction)
///     }
public struct MacSheetLayout<Content: View, Leading: View, Buttons: View>: View {
    private let title: String
    private let content: Content
    private let leading: Leading
    private let buttons: Buttons

    public init(
        _ title: String, @ViewBuilder content: () -> Content, @ViewBuilder leading: () -> Leading,
        @ViewBuilder buttons: () -> Buttons
    ) {
        self.title = title
        self.content = content()
        self.leading = leading()
        self.buttons = buttons()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            content
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 16)
                buttons
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
    }
}

extension MacSheetLayout where Leading == EmptyView {
    public init(_ title: String, @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) {
        self.init(title, content: content, leading: { EmptyView() }, buttons: buttons)
    }
}
#endif
