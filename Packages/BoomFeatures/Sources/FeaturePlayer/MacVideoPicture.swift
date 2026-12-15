#if os(macOS)
import AppKit
import BoomDesign
import BoomPlayer
import SwiftUI

/// Full Now Playing's Song / Video switch, for a track that has a video. While the picture gets ready a small
/// spinner shows beside it; when the picture cannot be had, a line under it says so and the cover stays.
struct MacVideoSwitch: View {
    let store: VideoStore

    var body: some View {
        let state = store.state
        VStack(spacing: 6) {
            Picker("Show", selection: Binding(get: { state.mode }, set: { store.choose($0) })) {
                Text("Song").tag(VideoMode.song)
                Text("Video").tag(VideoMode.video)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .overlay(alignment: .trailing) {
                if case .video(.gettingReady) = state {
                    ProgressView()
                        .controlSize(.small)
                        .offset(x: 26)
                        .accessibilityLabel("Getting the video ready")
                }
            }
            .help("Show the song's cover or its video")
            .accessibilityLabel("Cover or video")
            if case .video(.failed(_, let message)) = state {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(BoomColor.textSecondary)
                    .lineLimit(1)
            }
        }
    }
}

/// The moving picture, in step with the sound. It tells the store whether it is on screen and when its first picture
/// is up, and draws only while its picture is wanted.
struct MacVideoPicture: NSViewRepresentable {
    let store: VideoStore
    /// Passed in so that a change of state reaches `updateNSView`.
    let state: VideoState
    /// Whether its window can be seen (`isOnScreen`, from the window's watcher).
    let isOnScreen: Bool

    func makeNSView(context: Context) -> PictureHostView {
        PictureHostView(store: store)
    }

    func updateNSView(_ view: PictureHostView, context: Context) {
        view.show(onScreen: isOnScreen)
    }

    static func dismantleNSView(_ view: PictureHostView, coordinator: ()) {
        view.leave()
    }
}

final class PictureHostView: NSView {
    private let store: VideoStore
    private let feeder = PictureFeeder()
    private var ticker: Timer?

    init(store: VideoStore) {
        self.store = store
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.addSublayer(feeder.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        feeder.layer.frame = bounds
        CATransaction.commit()
    }

    /// Tells the store whether the picture can be seen, then ticks or stops for the state that follows.
    func show(onScreen: Bool) {
        store.setOnScreen(onScreen, viewer: ObjectIdentifier(self))
        follow(store.state)
    }

    /// Ticks while a picture is wanted; lets go of the decoded pictures otherwise.
    func follow(_ state: VideoState) {
        if state.wantedSource != nil {
            guard ticker == nil else { return }
            let ticker = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(ticker, forMode: .common)
            self.ticker = ticker
            tick()
        } else if ticker != nil {
            ticker?.invalidate()
            ticker = nil
            feeder.stop()
        }
    }

    /// Now Playing closed, or the track's switch went away.
    func leave() {
        follow(.song)
        store.setOnScreen(false, viewer: ObjectIdentifier(self))
    }

    private func tick() {
        guard let source = store.state.wantedSource, let track = store.picture else { return }
        switch feeder.tick(track, at: store.videoTime, playing: store.isPlaying) {
        case .waiting: break
        case .shown: store.pictureShown(for: source)
        case .missing: store.pictureMissing(for: source)
        case .failed(let message): store.pictureFailed(for: source, message)
        }
    }
}
#endif
