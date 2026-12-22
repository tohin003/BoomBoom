import BoomDesign
import RenewerCore
import RenewerKit
import SwiftUI

/// The iPhone app's 7-day signing, in the menu bar panel: how long it has left, Renew now, and Renew automatically.
/// The words and the decisions are the renewer's own; this only shows them.
struct RenewalSection: View {
    let renewer: RenewerModel
    @Environment(\.isOnScreen) private var isOnScreen

    var body: some View {
        let words = renewer.panelWords
        VStack(alignment: .leading, spacing: 2) {
            Text(Copy.panelTitle)
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(words.state)
                        .monospacedDigit()
                    if let note = words.note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                // Behind the spinner the symbol keeps its place, so the lines beside it stay where they are.
                Image(systemName: "iphone")
                    .opacity(renewer.isRenewing ? 0 : 1)
                    .overlay {
                        if renewer.isRenewing && isOnScreen { ProgressView().controlSize(.small) }
                    }
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            MenuRow(title: Copy.panelRenewNow, systemImage: "arrow.clockwise") { renewer.renewNow() }
                .disabled(!renewer.canRenewNow)
            Toggle(isOn: Binding(get: { renewer.autoRenew }, set: { renewer.setAutoRenew($0) })) {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Copy.panelRenewAutomatically)
                        Text(Copy.panelAutomaticNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(BoomColor.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .disabled(!renewer.canSwitch)
        }
        // Opened, the panel shows the dates and the other renewer as they are now, not as of the last minute's look.
        .onChange(of: isOnScreen, initial: true) { _, seen in
            if seen { Task { await renewer.refresh() } }
        }
    }
}
