import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import BoomAudio

private func opusSong(isWhole: Bool = true) throws -> (TrackBuffer, AudioTrackInfo, [AudioPacket]) {
    let url = try #require(Bundle.module.url(forResource: "sine-opus.webm", withExtension: nil, subdirectory: "Fixtures"))
    var info: AudioTrackInfo?, all: [AudioPacket] = []
    for event in try WebMDemuxer().feed(try Data(contentsOf: url)) {
        switch event {
        case .track(let track): info = track
        case .packets(let packets): all += packets
        }
    }
    let track = try #require(info), buffer = TrackBuffer()
    if isWhole {
        buffer.setTrack(track)
        buffer.append(all)
        buffer.seal()
    }
    return (buffer, track, all)
}

/// Waits, for at most twenty seconds, until `condition` holds.
private func wait(until condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

private func peak(_ samples: some Sequence<Float>) -> Float { samples.reduce(0) { max($0, abs($1)) } }

@Suite struct OutputActivityTests {
    private let now = DispatchTime.now()

    @Test func soundThatIsWantedRunsWhateverWasBefore() {
        for state in [OutputActivity.asleep, .running, .coolingDown(until: now)] { #expect(state.after(.wanted) == .running) }
    }

    @Test func soundThatIsOverCoolsDownFirst() {
        #expect(OutputActivity.running.after(.unwanted(until: now + 10)) == .coolingDown(until: now + 10))
        // Said twice, the first moment counts; asleep it stays asleep.
        #expect(OutputActivity.coolingDown(until: now + 10).after(.unwanted(until: now + 15)) == .coolingDown(until: now + 10))
        #expect(OutputActivity.asleep.after(.unwanted(until: now + 10)) == .asleep)
    }

    @Test func onlyACoolDownThatIsOverEndsInSleep() {
        let cooling = OutputActivity.coolingDown(until: now + 10)
        #expect(cooling.after(.timePassed(now: now + 9.9)) == cooling)
        #expect(cooling.after(.timePassed(now: now + 10)) == .asleep)
        #expect(OutputActivity.running.after(.timePassed(now: now + 99)) == .running)
        #expect(OutputActivity.asleep.after(.timePassed(now: now + 99)) == .asleep)
    }

    @Test func stoppedIsAsleepAtOnce() {
        for state in [OutputActivity.asleep, .running, .coolingDown(until: now)] { #expect(state.after(.stopped) == .asleep) }
    }
}

/// The pipeline's timer stands still while nothing can change, and whatever gives it work starts it.
@Suite struct PipelineIdleTests {
    /// Pulls sound as the hardware does, faster, until `count` frames were heard or nothing more comes for a while.
    private func hear(_ pipeline: PlaybackPipeline, frames count: Int) -> [Float] {
        var heard: [Float] = [], left = [Float](repeating: 0, count: 480), right = left
        var quiet = 0
        while heard.count < count, quiet < 1_000 {
            if pipeline.render(left: &left, right: &right, frames: 480, at: 0) { quiet += 1 } else { heard += left; quiet = 0 }
            usleep(500)
        }
        return heard
    }

    private func held(_ buffer: TrackBuffer, at seconds: Double = 0) async -> (PlaybackPipeline, PipelineItem) {
        let pipeline = PlaybackPipeline(), item = PipelineItem(buffer: buffer)
        pipeline.load(item, at: seconds, autoplay: false)
        #expect(await wait { pipeline.isAsleep })
        return (pipeline, item)
    }

    @Test func aHeldSongSleepsWithAFullRingAndPlaysWhole() async throws {
        let (pipeline, _) = await held(try opusSong().0)
        defer { pipeline.stop() }
        #expect((pipeline.decoded?.frames.count ?? 0) > 250_000)
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        #expect(!pipeline.isAsleep)
        // More than the ring holds, so the timer went on decoding.
        #expect(abs(hear(pipeline, frames: 700_000).count - (601 * 960 - 312)) < 1_500)
        #expect(await wait { pipeline.isAsleep }, "after the last song's end")
    }

    @Test func pausedItSleepsAndCarriesOnWhereItWas() async throws {
        let (pipeline, _) = await held(try opusSong().0)
        defer { pipeline.stop() }
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        _ = hear(pipeline, frames: 48_000)
        pipeline.pause()
        #expect(await wait { !pipeline.isSounding })
        #expect(!pipeline.isAsleep, "the fade is still to come")
        var left = [Float](repeating: 0, count: 480), right = left
        for _ in 0..<2 { _ = pipeline.render(left: &left, right: &right, frames: 480, at: 0) }
        #expect(await wait { pipeline.isAsleep })
        let place = pipeline.position
        for _ in 0..<5 {
            pipeline.play()
            pipeline.pause()
        }
        #expect(await wait { pipeline.isAsleep || !pipeline.isSounding })
        #expect(pipeline.position == place)
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        #expect(peak(hear(pipeline, frames: 4_800).suffix(960)) > 0.1)
        #expect(abs(pipeline.position - place - 0.1) < 0.02)
    }

    @Test func aJumpAndAnotherSongWhileAsleep() async throws {
        let (pipeline, _) = await held(try opusSong().0)
        defer { pipeline.stop() }
        pipeline.seek(to: 11)
        #expect(await wait { pipeline.isAsleep && pipeline.decoded != nil })
        #expect(pipeline.position == 11)
        let other = PipelineItem(buffer: try opusSong().0)
        pipeline.load(other, at: 10, autoplay: true)
        #expect(await wait { pipeline.isSounding })
        #expect(pipeline.currentItemID == other.id)
        #expect(abs(hear(pipeline, frames: 200_000).count - 96_000) < 1_500)
    }

    @Test func audioThatArrivesWakesASongPausedWhileItWasLoading() async throws {
        let (buffer, info, packets) = try opusSong(isWhole: false)
        let (pipeline, _) = await held(buffer)
        defer { pipeline.stop() }
        #expect(pipeline.decoded?.frames.count == 0)
        buffer.setTrack(info)
        buffer.append(Array(packets[..<100]))
        #expect(await wait { (pipeline.decoded?.frames.count ?? 0) > 95_000 && pipeline.isAsleep })
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        // Out of audio and wanting more, it stays awake.
        #expect(hear(pipeline, frames: 200_000).count < 97_000)
        #expect(!pipeline.isAsleep)
        buffer.append(Array(packets[100...]))
        buffer.seal()
        #expect(await wait { pipeline.isSounding })
    }

    @Test func aNextSongNamedWhileAsleepJoinsOn() async throws {
        let (pipeline, _) = await held(try opusSong().0, at: 11)
        defer { pipeline.stop() }
        let next = PipelineItem(buffer: try opusSong().0)
        pipeline.setNext(next)
        #expect(await wait { (pipeline.decoded?.frames.count ?? 0) > 250_000 && pipeline.isAsleep })
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        #expect(hear(pipeline, frames: 96_000).count >= 96_000)
        #expect(await wait { pipeline.currentItemID == next.id })
    }

    @Test func aLevelChangedWhileAsleepIsHeard() async throws {
        let (pipeline, item) = await held(try opusSong().0)
        defer { pipeline.stop() }
        pipeline.setItemGain(0.25, for: item.id)
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        #expect(abs(peak(hear(pipeline, frames: 48_000).suffix(24_000)) - 0.125 / 4) < 0.005)
    }
}

/// The engine itself, rendered without hardware.
@Suite struct OutputIdleTests {
    private func playing(coolDown: TimeInterval) async throws -> (AudioOutput, PlaybackPipeline) {
        let pipeline = PlaybackPipeline(), output = AudioOutput(pipeline: pipeline, coolDown: coolDown)
        try output.enableOfflineRendering(maximumFrames: 480)
        try output.start()
        pipeline.load(PipelineItem(buffer: try opusSong().0), at: 0, autoplay: true)
        #expect(await wait { pipeline.isSounding })
        return (output, pipeline)
    }

    private func render(_ output: AudioOutput, frames: Int) throws -> [Float] {
        var heard: [Float] = []
        while heard.count < frames {
            let buffer = try output.renderOffline(frames: 480)
            heard += UnsafeBufferPointer(start: try #require(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
        }
        return heard
    }

    @Test func itSleepsAfterTheCoolDownAndComesBackWhereItWas() async throws {
        let (output, pipeline) = try await playing(coolDown: 0.3)
        defer { output.stop(); pipeline.stop() }
        _ = try render(output, frames: 24_000)
        pipeline.pause()
        #expect(await wait { !pipeline.isSounding })
        // The fade, the look-ahead's tail and the meters run out before it sleeps, as they do in ten seconds. On a busy
        // Mac the cool-down could end in the middle of this, so it starts after it.
        _ = try render(output, frames: 4 * 48_000)
        output.rest()
        #expect(output.isRunning)
        #expect(await wait { !output.isRunning && pipeline.isAsleep })
        _ = output.takeLevels()
        let levels = output.takeLevels()
        #expect(max(levels.peakLeft, levels.peakRight, levels.rmsLeft, levels.rmsRight) == 0)
        #expect(output.spectrum(bands: 24).allSatisfy { $0 < -100 })
        #expect(output.listenAhead(at: CACurrentMediaTime() + 1).ear == nil)

        // Set while asleep, heard after it.
        var profile = SoundProfile()
        profile.isEnabled = true
        profile.preamp = -6
        output.apply(profile)
        let place = pipeline.position
        try output.start()
        pipeline.play()
        #expect(await wait { pipeline.isSounding })
        let heard = try render(output, frames: 14_400)
        #expect(pipeline.position > place && pipeline.position <= place + 0.31)
        #expect(abs(peak(heard.suffix(4_800)) - 0.0627) < 0.004)
        // No click: a 440 Hz tone at this level moves by less than this from one sample to the next.
        #expect(zip(heard, heard.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 })
        // No hole: from the first sound on, never silent for longer than the tone's zero crossings.
        let first = try #require(heard.firstIndex { $0 != 0 })
        #expect(first < 2_400)
        #expect(!heard[(first + 960)...].split(whereSeparator: { abs($0) > 0.002 }).contains { $0.count > 24 })
        // Asked right after a block has come out: on a busy Mac the checks above can outlast the moment the last one was for.
        #expect(await wait {
            _ = try? output.renderOffline(frames: 480)
            return output.listenAhead(at: CACurrentMediaTime() + output.outputLatency + 0.02).ear?.stream == pipeline.decoded?.ring
        })
        #expect(output.takeLevels().peakLeft > 0.05)
    }

    @Test func playPressedDuringTheCoolDownKeepsItRunning() async throws {
        let (output, pipeline) = try await playing(coolDown: 0.2)
        defer { output.stop(); pipeline.stop() }
        for _ in 0..<5 {
            output.rest()
            try output.start()
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(output.isRunning)
        output.rest()
        #expect(await wait { !output.isRunning })
    }

    /// What `start()` costs on the real device after each sleep, at volume nothing: only when asked, with BOOM_DEVICE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOOM_DEVICE"] == "1"))
    func theFirstSoundAfterSleepOnTheDevice() async throws {
        let pipeline = PlaybackPipeline(), output = AudioOutput(pipeline: pipeline, coolDown: 0.5)
        output.setOutputVolume(0)
        defer { output.stop(); pipeline.stop() }
        pipeline.load(PipelineItem(buffer: try opusSong().0), at: 0, autoplay: false)
        var rendered: [Double] = [], device: [Double] = [], calls: [Double] = []
        // The first start of a run sets the whole engine up; the ten after it follow a sleep.
        for turn in 0..<11 {
            #expect(await wait { pipeline.isAsleep && !output.isRunning })
            pipeline.takeMarks { _ in }
            let place = pipeline.position, clicked = CACurrentMediaTime()
            try output.start()
            pipeline.play()
            calls.append((CACurrentMediaTime() - clicked) * 1000)
            while pipeline.position == place, CACurrentMediaTime() < clicked + 2 { usleep(200) }
            rendered.append((CACurrentMediaTime() - clicked) * 1000)
            usleep(20_000)
            var first: Double?
            pipeline.takeMarks { first = first ?? $0.time }
            device.append((try #require(first) - clicked) * 1000)
            try await Task.sleep(for: .milliseconds(300))
            pipeline.pause()
            output.rest()
            if turn == 0 { (calls, rendered, device) = ([], [], []) }
        }
        for (name, values) in [("calls return", calls), ("first sound rendered", rendered), ("it reaches the device", device)] {
            let sorted = values.sorted()
            print(String(format: "BOOM wake, %@: median %.1f ms, worst %.1f ms", name, (sorted[4] + sorted[5]) / 2, sorted[9]), values.map { Int($0) })
        }
        #expect(device.allSatisfy { $0 < 150 })
    }
}
