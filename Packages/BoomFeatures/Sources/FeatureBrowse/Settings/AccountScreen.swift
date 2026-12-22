#if os(iOS)
import BoomDesign
import BoomPlayer
import SwiftUI

/// The account sheet: the accounts, then the settings, with a stack of its own for Downloads.
public struct AccountScreen: View {
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            SettingsScreen()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("account.done")
                    }
                }
                .navigationDestination(for: BrowseRoute.self) { RouteScreen(route: $0) }
        }
        .preferredColorScheme(.dark)
    }
}

/// The account's picture at the end of a tab root's bar; it opens the account sheet, signed in or not.
struct AccountButton: View {
    @Environment(AppServices.self) private var services
    @Environment(ShellRouter.self) private var router

    var body: some View {
        let session = services.session
        Button {
            router.show(.account)
        } label: {
            if let account = session.account {
                ArtworkView(account.artwork, width: 36, isCircle: true)
            } else {
                Image(systemName: session.isSignedIn || !session.accounts.isEmpty
                    ? "person.crop.circle.fill" : "person.crop.circle")
                    .font(.system(size: 28))
                    .frame(width: 36, height: 36)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Account and settings")
        .accessibilityIdentifier("topbar.account")
    }
}
#endif
