#if os(macOS)
import SwiftUI

/// A switch laid out as a row of System Settings: the label and its note on the left, the switch at the right edge.
/// The pages were drawn for the iPhone, whose toggles look like this; the Mac's own default is a checkbox beside the
/// label.
public struct SwitchRowToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}
#endif
