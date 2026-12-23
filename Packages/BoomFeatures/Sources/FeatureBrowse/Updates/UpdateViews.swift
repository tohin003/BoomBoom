import BoomDesign
import SwiftUI

/// The question about a newer version: a card over a corner of the pages, as a notification is. It is part of the window
/// and takes neither the keyboard nor the front from anything; what lies over the pages, as Now Playing, lies over it too.
/// On the Mac it also shows the download it started.
public struct UpdateCard: View {
    private let updates: UpdateStore
    @Environment(\.appearsActive) private var isActive
    @Environment(\.openURL) private var openURL

    public init(updates: UpdateStore) {
        self.updates = updates
    }

    public var body: some View {
        Group {
            if isShown {
                content
                    .padding(16)
                    .frame(maxWidth: 360, alignment: .leading)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
                    .padding(12)
                    .transition(.opacity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("update.card")
                    .onAppear {
                        guard let release = updates.state.release else { return }
                        AccessibilityNotification.Announcement("BoomBoom \(release.version) is here").post()
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: isShown)
    }

    private var isShown: Bool {
        #if os(macOS)
        if updates.download.state != .none { return true }
        #endif
        if case .available(_, isAsking: true) = updates.state { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        if updates.download.state != .none {
            UpdateDownloadView(download: updates.download)
        } else {
            question
        }
        #else
        question
        #endif
    }

    @ViewBuilder
    private var question: some View {
        if let release = updates.state.release {
            VStack(alignment: .leading, spacing: 12) {
                ReleaseText(release: release)
                HStack {
                    Spacer()
                    Button { updates.putOff() } label: { Text("Later").foregroundStyle(BoomColor.textPrimary) }
                        .buttonStyle(.glass)
                        // Any tint would fill it as it does the other button.
                        .tint(nil)
                        .accessibilityIdentifier("update.later")
                    #if os(macOS)
                    Button {
                        if updates.offersDownload { return updates.fetch() }
                        openURL(release.page)
                        updates.putOff()
                    } label: {
                        // Behind other windows the system leaves the yellow out.
                        Text(updates.offersDownload ? "Download" : "Open the page")
                            .foregroundStyle(isActive ? BoomColor.onAccent : BoomColor.textPrimary)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(BoomColor.accent)
                    .accessibilityIdentifier("update.download")
                    #else
                    HowToUpdateButton(release: release, isProminent: true, onClosed: { updates.putOff() })
                    #endif
                }
            }
        }
    }
}

private struct ReleaseText: View {
    let release: AppRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("BoomBoom \(release.version) is here")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(release.notes.enumerated()), id: \.offset) { _, note in
                Text("• " + note)
                    .font(.callout)
                    .foregroundStyle(BoomColor.textSecondary)
                    .lineLimit(2)
            }
        }
    }
}

/// The settings' lines about updates: what is known, and the button that looks now. The version itself has a line above.
struct UpdateRows: View {
    @Environment(UpdateStore.self) private var updates: UpdateStore?

    var body: some View {
        // The demo apps have none.
        if let updates {
            row(updates)
            #if os(macOS)
            if updates.download.state != .none {
                UpdateDownloadView(download: updates.download)
            } else if let release = updates.state.release {
                newer(release) {
                    if updates.offersDownload {
                        Button("Download") { updates.fetch() }
                    } else {
                        Link("Open the page", destination: release.page)
                    }
                }
            }
            #else
            if let release = updates.state.release {
                newer(release) { HowToUpdateButton(release: release) }
            }
            #endif
        }
    }

    private func row(_ updates: UpdateStore) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Updates")
                    .font(BoomFont.itemTitle)
                    .foregroundStyle(BoomColor.textPrimary)
                if let text = updates.state.text {
                    Text(text)
                        .font(BoomFont.itemSubtitle)
                        .foregroundStyle(BoomColor.textSecondary)
                        .accessibilityIdentifier("settings.updates.state")
                }
            }
            Spacer()
            Button(DeviceText.title("Check for updates")) { Task { await updates.look(byHand: true) } }
                .disabled(updates.state.isChecking)
                .accessibilityIdentifier("settings.updates.check")
        }
    }

    private func newer(_ release: AppRelease, @ViewBuilder button: () -> some View) -> some View {
        HStack(alignment: .top) {
            ReleaseText(release: release)
            Spacer()
            button()
        }
    }
}

private extension UpdateState {
    var isChecking: Bool { if case .checking = self { true } else { false } }

    var text: String? {
        switch self {
        case .idle: nil
        case .checking: "Checking…"
        case .available: "A new version is there."
        case .upToDate: "You have the newest version."
        case .failed: "Could not check. Try again later."
        }
    }
}

#if os(macOS)
/// The download: how far it is, and what to do once it is there.
private struct UpdateDownloadView: View {
    let download: UpdateDownloader

    var body: some View {
        switch download.state {
        case .none: EmptyView()
        case .fetching(let release, _, let percent):
            VStack(alignment: .leading, spacing: 8) {
                Text("Downloading BoomBoom \(release.version)").font(.headline)
                ProgressView(value: Double(percent), total: 100)
                    .tint(BoomColor.accent)
                    .accessibilityLabel("Download")
                HStack {
                    Text("\(percent)% of \(settingsBytes(Int64(release.file?.size ?? 0)))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(BoomColor.textSecondary)
                    Spacer()
                    Button("Cancel") { download.close() }
                }
            }
        case .ready(let release, _):
            said(
                "BoomBoom \(release.version) is in your Downloads folder",
                "Quit BoomBoom. In the window of the disk image, drag the new BoomBoom over the old one in Applications, "
                    + "and choose Replace.") {
                Button("Close") { download.close() }
                Button("Open Disk Image") { download.openAgain() }
            }
        case .failed(let release, let failure):
            said("BoomBoom \(release.version) could not be downloaded", failure.text) {
                Button("Close") { download.close() }
                Button("Try Again") { download.start(release) }
            }
        }
    }

    private func said(_ title: String, _ text: String, @ViewBuilder buttons: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(text)
                .font(.callout)
                .foregroundStyle(BoomColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                buttons()
            }
        }
    }
}

private extension UpdateDownload.Failure {
    var text: String {
        switch self {
        case .notFetched: "The connection failed. Try again later."
        case .damaged: "The file that arrived is not the one that was released, so it was deleted."
        case .notSaved: "It could not be saved in your Downloads folder."
        }
    }
}
#else
/// An iPhone build comes from the listener's Mac: in place of a download, what to do there.
private struct HowToUpdateButton: View {
    let release: AppRelease
    var isProminent = false
    var onClosed: () -> Void = {}
    @State private var isShown = false

    var body: some View {
        // The style is the button's own: put on this view, it would reach the sheet's buttons too.
        Group {
            if isProminent {
                Button { isShown = true } label: { Text("How to update").foregroundStyle(BoomColor.onAccent) }
                    .buttonStyle(.glassProminent)
                    .tint(BoomColor.accent)
            } else {
                Button("How to update") { isShown = true }
            }
        }
        .accessibilityIdentifier("update.how")
        .sheet(isPresented: $isShown, onDismiss: onClosed) { HowToUpdateSheet(release: release) }
    }
}

private struct HowToUpdateSheet: View {
    static let command = #"bash -c "$(curl -fsSL https://getboomboom.vercel.app/iphone.sh)""#

    let release: AppRelease
    @Environment(\.dismiss) private var dismiss
    @State private var isCopied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your Mac builds BoomBoom for your iPhone. Connect the iPhone to the Mac, open Terminal there, "
                        + "paste this line and press Return.")
                    Text(Self.command)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("update.command")
                    Button(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = Self.command
                        isCopied = true
                    }
                    ShareLink(item: Self.command) { Label("Send to your Mac", systemImage: "square.and.arrow.up") }
                }
                Section {
                    Link(destination: release.page) { Label("Open the BoomBoom page", systemImage: "safari") }
                }
            }
            .navigationTitle("Update to \(release.version)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(BoomColor.accent)
        .preferredColorScheme(.dark)
    }
}
#endif
