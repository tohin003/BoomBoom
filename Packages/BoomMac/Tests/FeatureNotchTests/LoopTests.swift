import AVFoundation
import Foundation
import Testing
@testable import FeatureNotch

/// GarageBand's drum loops, where they are installed: real recordings and machines of several genres, whose tempo is written in
/// the file. Two of each folder, the first by name.
struct LoopTests {
    static let loops: [URL] = [
        "01 Hip Hop", "02 Electro House", "03 Dubstep", "04 Modern RnB", "07 Chillwave", "09 Disco Funk", "10 Vintage Breaks",
    ].flatMap { folder -> [URL] in
        let all = try? FileManager.default.contentsOfDirectory(
            at: URL(filePath: "/Library/Audio/Apple Loops/Apple/\(folder)"), includingPropertiesForKeys: nil)
        return Array((all ?? []).filter { url in
            url.pathExtension == "caf" && ["Beat 0", "Break.caf", " Beat.caf"].contains { url.lastPathComponent.contains($0) }
        }.sorted { $0.path < $1.path }.prefix(2))
    }

    /// The loop at 48 kHz, played again and again, and how long one beat of it lasts.
    private func load(_ url: URL, seconds: Double) throws -> (sound: Sound, beat: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Sound.rate, channels: 2))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: input)
        let converter = try #require(AVAudioConverter(from: file.processingFormat, to: format))
        converter.primeMethod = .none
        let length = Double(file.length) / file.processingFormat.sampleRate
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length * Sound.rate) + 100))
        var isGiven = false
        converter.convert(to: output, error: nil) { _, state in
            state.pointee = isGiven ? .endOfStream : .haveData
            defer { isGiven = true }
            return isGiven ? nil : input
        }
        let channels = try #require(output.floatChannelData), frames = Int((length * Sound.rate).rounded(.down))
        var sound = Sound(seconds: seconds)
        for frame in sound.left.indices {
            sound.left[frame] = channels[0][frame % frames]
            sound.right[frame] = channels[1][frame % frames]
        }
        // Among the names and values, each ended by a zero, that the file ends with.
        let data = try Data(contentsOf: url)
        let name = try #require(data.range(of: Data("beat count\0".utf8)))
        let count = try #require(Double(String(decoding: data[name.upperBound...].prefix { $0 != 0 }, as: UTF8.self)))
        return (sound, Double(frames) / Sound.rate / count)
    }

    @Test(.enabled(if: loops.count >= 12)) func kicksFallOnTheGridAndNobodySings() throws {
        var kicks = 0, onEighths = 0, onSixteenths = 0
        for url in Self.loops {
            let (sound, beat) = try load(url, seconds: 12), room = ListeningRoom()
            room.load(try sound.song())
            room.run(11.5)
            let jumps = room.jumps(\.kick).map { $0 - room.songStart }
            func share(on step: Double) -> Int {
                jumps.filter { abs(($0 / step).rounded() * step - $0) <= 0.035 }.count
            }
            let voice = room.pictures.reduce(0) { $0 + $1.frame.voice } / Double(room.pictures.count)
            print(String(
                format: "LOOP %@ (%.0f bpm): %d kicks, %d on eighths, %d on sixteenths; voice %.3f", url.lastPathComponent, 60 / beat,
                jumps.count, share(on: beat / 2), share(on: beat / 4), voice))
            kicks += jumps.count
            onEighths += share(on: beat / 2)
            onSixteenths += share(on: beat / 4)
            #expect(jumps.count >= 5)
            #expect(voice < 0.15)
        }
        print("LOOP all: \(kicks) kicks, \(onEighths) on eighths, \(onSixteenths) on sixteenths")
        // These beats play sixteenths too: the rest of the grid counts as on it.
        #expect(Double(onSixteenths) >= 0.95 * Double(kicks))
    }
}
