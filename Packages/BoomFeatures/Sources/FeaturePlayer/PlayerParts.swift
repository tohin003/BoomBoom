import AVKit
import BoomDesign
import BoomModels
import BoomPlayer
import SwiftUI

// MARK: Cover

// The iPhone's player only.
#if os(iOS)
/// The large cover, with the songs before and after it waiting off to the sides: a sideways swipe slides to them. As the
/// thumbnail beside the title it is the playing song's cover alone, and a tap brings it back.
struct CoverCarousel: View {
    /// The cover is drawn at this width and scaled, so that it stays the same picture while it shrinks and grows.
    static let drawnWidth: CGFloat = 400

    let side: CGFloat
    /// From the middle to the middle of the next cover, which waits just outside the screen.
    let reach: CGFloat
    /// Set while the cover is a thumbnail: brings it back to its place.
    let showCover: (() -> Void)?

    @Environment(AppServices.self) private var services
    @State private var slide: CGFloat = 0
    @State private var swipe = Swipe.idle

    /// What a touch on the cover is doing.
    private enum Swipe: Equatable {
        case idle
        /// A finger moves the covers.
        case dragging
        /// Sliding the rest of the way to a neighbour; that entry plays once it gets there. Touches wait.
        case settling(onto: UUID)
    }

    private struct Slot: Identifiable {
        let id: UUID
        let song: Song
        let position: Int
    }

    var body: some View {
        let slots = slots(of: services.player)
        let isThumbnail = showCover != nil
        let isResting = !isThumbnail && !services.player.isPlayingOrAboutTo
        ZStack {
            ForEach(slots) { slot in
                CoverImage(song: slot.song, side: side, cornerRadius: isThumbnail ? 6 : 12)
                    .scaleEffect(isResting ? 0.8 : 1)
                    .offset(x: slide + CGFloat(slot.position) * reach)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0.25), value: isResting)
        .frame(width: side, height: side)
        .contentShape(Rectangle())
        .gesture(SidewaysPan { drag($0, slots: slots, step: reach) })
        .onTapGesture { showCover?() }
        .accessibilityElement()
        .accessibilityLabel(isThumbnail ? "Show cover" : "Cover")
        .accessibilityAddTraits(isThumbnail ? .isButton : .isImage)
        .accessibilityHidden(!isThumbnail)
    }

    private func slots(of player: PlayerStore) -> [Slot] {
        guard let index = player.currentIndex else { return [] }
        let queue = player.queue
        var slots = [Slot(id: queue[index].id, song: queue[index].song, position: 0)]
        if showCover != nil { return slots }
        if index > 0 {
            slots.append(Slot(id: queue[index - 1].id, song: queue[index - 1].song, position: -1))
        }
        if index + 1 < queue.count {
            slots.append(Slot(id: queue[index + 1].id, song: queue[index + 1].song, position: 1))
        }
        return slots
    }

    private func drag(_ event: SidewaysPan.Event, slots: [Slot], step: CGFloat) {
        switch event {
        case .moved(let dx):
            if case .settling = swipe { return }
            guard showCover == nil else { return }
            swipe = .dragging
            let hasNeighbour = slots.contains { $0.position == (dx < 0 ? 1 : -1) }
            slide = hasNeighbour ? dx : dx / 3
        case .ended(let dx, let predicted):
            guard swipe == .dragging else { return }
            let following = slots.first { $0.position == 1 }
            // Straight to the song before, even late into this one: the cover already shows it.
            let before = slots.first { $0.position == -1 }
            if dx < -side * 0.28 || predicted < -side * 0.6, let following {
                settle(onto: following.id, at: -step)
            } else if dx > side * 0.28 || predicted > side * 0.6, let before {
                settle(onto: before.id, at: step)
            } else {
                springBack()
            }
        case .cancelled:
            if swipe == .dragging { springBack() }
        }
    }

    private func springBack() {
        swipe = .idle
        withAnimation(.spring(duration: 0.35, bounce: 0.2)) { slide = 0 }
    }

    /// Slides the neighbour into the middle, then plays it. The entry is fixed when the finger lifts, so a song that
    /// ends during the slide does not make it skip one further.
    private func settle(onto entryID: UUID, at target: CGFloat) {
        let player = services.player
        swipe = .settling(onto: entryID)
        withAnimation(.spring(duration: 0.28, bounce: 0), completionCriteria: .logicallyComplete) {
            slide = target
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if player.currentEntryID != entryID { player.jump(to: entryID) }
                slide = 0
                swipe = .idle
            }
        }
    }
}

/// A finger moving sideways. One that starts up or down is left to the system, whose drag down closes the player.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    enum Event {
        case moved(CGFloat)
        /// Lifted, and where the finger's speed would have carried it.
        case ended(CGFloat, predicted: CGFloat)
        /// The system took the touch away (a call, Control Center).
        case cancelled
    }

    let onEvent: (Event) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed: onEvent(.moved(dx))
        case .ended: onEvent(.ended(dx, predicted: dx + pan.velocity(in: pan.view).x * 0.25))
        case .cancelled, .failed: onEvent(.cancelled)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}

/// A square cover, or a video's wide still at the same width.
private struct CoverImage: View {
    let song: Song
    let side: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        let width = CoverCarousel.drawnWidth
        let shape = RoundedRectangle(cornerRadius: cornerRadius * width / side, style: .continuous)
        ArtworkView(song.artwork, width: width, height: song.kind == .video ? width * 9 / 16 : width, cornerRadius: 0)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.08), lineWidth: width / side) }
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            .scaleEffect(side / width)
            .frame(width: side, height: side)
    }
}

#endif

// MARK: Scrubber

/// The song's position: a capsule without a thumb, white on white, that swells under a finger or the pointer and gives a
/// little when pulled past an end. Dragging previews the time and seeks on release only. The only part of the page that
/// redraws as time runs, and only while its window can be seen.
struct Scrubber: View {
    let player: PlayerStore
    /// The Mac's player bar: the times either side of a thinner track.
    var isInline = false

    @Environment(\.isOnScreen) private var isOnScreen
    /// The clock as it read when the window stopped being seen, shown without reading the clock again; nil while the
    /// window can be seen and the scrubber follows the clock.
    @State private var frozen: ClockReading?
    @State private var width: CGFloat = 1
    @State private var scrub = Scrub.idle
    @GestureState private var isTouching = false
    @State private var showsLength = false
    @State private var isHovering = false

    /// The held position's situation. Each case names the queue entry it was for: once another song is playing it no longer
    /// applies, so it is neither shown nor sought.
    private enum Scrub: Equatable {
        case idle
        /// A finger holds the position at `fraction`, and is `past` points beyond the start (less than 0) or the end;
        /// nothing is sought until it lifts.
        case dragging(fraction: Double, past: CGFloat, entry: UUID)
        /// Lifted and sought. The engine moves a moment later than asked, so the position holds `fraction` until the
        /// clock reports the new place (or a short while passes) instead of flicking back to where the song was.
        case landing(fraction: Double, entry: UUID, since: Date)
    }

    /// How long a seek may take to show up in the clock before the thumb follows the clock again.
    private static let landingTimeout: Duration = .seconds(1.5)

    var body: some View {
        let clock = frozen ?? ClockReading(player.clock)
        let duration = clock.duration
        let held = heldFraction
        let fraction = held ?? clock.progress
        let isDragging = isDraggingThisSong
        Group {
            if isInline {
                HStack(spacing: 8) {
                    elapsed(held.map { $0 * duration } ?? clock.position, isDragging: isDragging)
                        .frame(minWidth: 36, alignment: .trailing)
                    track(clock: clock, duration: duration, fraction: fraction, isDragging: isDragging)
                    length(duration: duration, fraction: fraction, isDragging: isDragging)
                        .frame(minWidth: 36, alignment: .leading)
                }
                .font(BoomFont.time)
            } else {
                VStack(spacing: 0) {
                    track(clock: clock, duration: duration, fraction: fraction, isDragging: isDragging)
                    HStack {
                        elapsed(held.map { $0 * duration } ?? clock.position, isDragging: isDragging)
                        Spacer()
                        length(duration: duration, fraction: fraction, isDragging: isDragging)
                    }
                    .font(BoomFont.time)
                }
            }
        }
        .onChange(of: isOnScreen, initial: true) { _, seen in frozen = seen ? nil : ClockReading(player.clock) }
        .onChange(of: clock.position) { _, position in landIfArrived(at: position, duration: duration) }
        .onChange(of: player.currentEntryID) { _, _ in
            // A song change ends a landing at once. A drag stays (its finger is still down) but no longer counts.
            if case .landing = scrub { scrub = .idle }
        }
        .task(id: landingStart) {
            guard landingStart != nil else { return }
            try? await Task.sleep(for: Self.landingTimeout)
            guard !Task.isCancelled, case .landing = scrub else { return }
            scrub = .idle
        }
    }

    private func track(clock: ClockReading, duration: TimeInterval, fraction: Double, isDragging: Bool) -> some View {
        let isRaised = isDragging || isHovering
        let pull = self.pull
        let height: CGFloat = isInline ? (isRaised ? 8 : 4) : (isRaised ? 14 : 7)
        return ZStack(alignment: .leading) {
            Color.white.opacity(0.2)
            Color.white.opacity(0.16)
                .scaleEffect(x: max(clock.bufferedFraction, fraction, 0.001), y: 1, anchor: .leading)
            Color.white.opacity(isRaised ? 1 : 0.8)
                .scaleEffect(x: max(fraction, 0.001), y: 1, anchor: .leading)
        }
        .clipShape(Capsule())
        .frame(height: height - abs(pull) / 5)
        .padding(.leading, min(pull, 0))
        .padding(.trailing, -max(pull, 0))
        .frame(height: isInline ? 16 : 24)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = max($0, 1) }
        .contentShape(Rectangle().inset(by: -8))
        .onHover { isHovering = $0 }
        .gesture(scrubGesture(duration: duration))
        // The track is the adjustable element; the length button beside the times stays its own control.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(boomTime(clock.position)) of \(boomTime(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.seek(to: clock.position + 10)
            case .decrement: player.seek(to: clock.position - 10)
            @unknown default: break
            }
        }
        .onDragCancel(isTouching: isTouching) {
            if case .dragging = scrub { scrub = .idle }
        }
        .animation(.snappy(duration: 0.25), value: isRaised)
        .animation(.snappy(duration: 0.25), value: pull == 0)
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: pull == 0) { _, isInside in !isInside }
        #endif
    }

    private func elapsed(_ time: TimeInterval, isDragging: Bool) -> some View {
        Text(boomTime(time))
            .foregroundStyle(isDragging ? BoomColor.textPrimary : BoomColor.textSecondary)
            .accessibilityHidden(true)
    }

    private func length(duration: TimeInterval, fraction: Double, isDragging: Bool) -> some View {
        Button {
            showsLength.toggle()
        } label: {
            Text(showsLength ? boomTime(duration) : "-" + boomTime(max(0, duration - fraction * duration)))
                .foregroundStyle(isDragging ? BoomColor.textPrimary : BoomColor.textSecondary)
                .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(PressButtonStyle())
        .accessibilityLabel(showsLength ? "Show time left" : "Show length")
        #if os(macOS)
        .help(showsLength ? "Show the time left" : "Show the song's length")
        #endif
    }

    /// Where the thumb is held instead of following the clock, while the drag or landing is for this song.
    private var heldFraction: Double? {
        switch scrub {
        case .dragging(let fraction, _, let entry), .landing(let fraction, let entry, _):
            entry == player.currentEntryID ? fraction : nil
        case .idle:
            nil
        }
    }

    private var isDraggingThisSong: Bool {
        if case .dragging(_, _, let entry) = scrub { return entry == player.currentEntryID }
        return false
    }

    /// How far the track gives towards a finger beyond its start (less than 0) or its end.
    private var pull: CGFloat {
        guard case .dragging(_, let past, _) = scrub, isDraggingThisSong, past != 0 else { return 0 }
        return (past < 0 ? -1 : 1) * min(pow(abs(past), 0.6), 14)
    }

    private var landingStart: Date? {
        if case .landing(_, _, let since) = scrub { return since }
        return nil
    }

    /// The clock first echoes the asked-for time at once (the store sets it), then the engine's real position. Only
    /// a report a little after the release, near the target, means the engine got there.
    private func landIfArrived(at position: TimeInterval, duration: TimeInterval) {
        guard case .landing(let fraction, _, let since) = scrub,
              Date.now.timeIntervalSince(since) > 0.25,
              abs(position - fraction * duration) < 1
        else { return }
        scrub = .idle
    }

    private func scrubGesture(duration: TimeInterval) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard duration > 0, let entry = player.currentEntryID else { return }
                // A drag begun on an earlier song stays dead until the finger lifts.
                if case .dragging(_, _, let held) = scrub, held != entry { return }
                let fraction = min(1, max(0, value.location.x / width))
                #if os(macOS)
                // The press itself may land on an end; only a drag that reaches one is felt.
                if case .dragging(let old, _, _) = scrub {
                    SliderMark.crossed(from: old, to: fraction, in: 0...1)?.play()
                }
                #endif
                let x = value.location.x
                scrub = .dragging(fraction: fraction, past: x < 0 ? x : max(x - width, 0), entry: entry)
            }
            .onEnded { value in
                guard case .dragging(_, _, let entry) = scrub else { return }
                guard duration > 0, entry == player.currentEntryID else {
                    scrub = .idle
                    return
                }
                let fraction = min(1, max(0, value.location.x / width))
                player.seek(to: fraction * duration)
                scrub = .landing(fraction: fraction, entry: entry, since: .now)
            }
    }
}

/// The clock's numbers at one moment.
private struct ClockReading {
    var position: TimeInterval
    var duration: TimeInterval
    var bufferedFraction: Double

    @MainActor
    init(_ clock: PlaybackClock) {
        position = clock.position
        duration = clock.duration
        bufferedFraction = clock.bufferedFraction
    }

    var progress: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
}

// MARK: AirPlay

// iPhone only: on the Mac the output is the system's choice.
#if os(iOS)
/// The system's AirPlay and Bluetooth route picker.
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor.white.withAlphaComponent(0.7)
        picker.activeTintColor = UIColor(BoomColor.accent)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif
