import Foundation

/// What came of taking in a correction.
public struct EqualizerImport: Sendable {
    public let preset: EqualizerPreset
    /// What of the file could not be taken as it was, in a sentence or two for the listener. Nil when all of it was.
    public let note: String?
}

/// The text headphone corrections come in: AutoEq's `ParametricEQ.txt`, which is what Equalizer APO reads.
///
///     Preamp: -6.2 dB
///     Filter 1: ON PK Fc 105 Hz Gain 5.5 dB Q 0.70
public enum EqualizerText {
    /// Why a text could not be taken in, in words for the listener.
    public enum Problem: LocalizedError, Equatable {
        case tooLarge, notText, empty, graphic, perChannel, noFilters

        public var errorDescription: String? {
            switch self {
            case .tooLarge: "This file is too large to be an equaliser setting."
            case .notText: "This file is not a text file."
            case .empty: "There is nothing in this file."
            case .graphic: "This is a GraphicEQ file. Choose the one called ParametricEQ instead."
            case .perChannel: "This file sets the left and the right side apart, which BoomBoom cannot do."
            case .noFilters: "No equaliser filters were found in this text."
            }
        }
    }

    struct Correction {
        var preamp: Float = 0
        var points: [EqualizerPoint] = []
        /// Filters beyond the limit; lines that could not be used; whether values were brought into range.
        var filtersLeftOut = 0, linesLeftOut = 0, wasAdjusted = false

        func note(clampedPreamp: Bool) -> String? {
            var sentences: [String] = []
            if filtersLeftOut > 0 {
                sentences.append("It has \(points.count + filtersLeftOut) filters; the first \(points.count) are used.")
            }
            if linesLeftOut > 0 {
                sentences.append(linesLeftOut == 1 ? "One line could not be used." : "\(linesLeftOut) lines could not be used.")
            }
            if wasAdjusted || clampedPreamp {
                sentences.append("Some values were beyond the equaliser's range and were brought into it.")
            }
            return sentences.isEmpty ? nil : sentences.joined(separator: " ")
        }
    }

    /// Corrections are a kilobyte or two.
    private static let largest = 256 * 1024

    static func read(_ data: Data) throws -> Correction {
        guard data.count <= largest else { throw Problem.tooLarge }
        let text = try text(in: data)
        var correction = Correction()
        var preamp = 0.0
        for line in text.split(whereSeparator: \.isNewline) {
            // "# a comment", also at the end of a line.
            let line = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let halves = line.split(separator: ":", maxSplits: 1)
            // A line that is only ":" has no halves at all.
            let command = halves.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let words = halves.count > 1 ? halves[1].split(whereSeparator: \.isWhitespace).map { $0.lowercased() } : []
            if command == "graphiceq" { throw Problem.graphic }
            if command == "channel", words != ["all"] { throw Problem.perChannel }
            if command == "channel" { continue }
            if command == "preamp", let value = words.first.flatMap({ number($0) }) {
                preamp += value
            } else if command.hasPrefix("filter"), words.dropFirst().first == "none" {
                continue    // an empty place in the program that wrote it
            } else if command.hasPrefix("filter"), let point = point(words, wasAdjusted: &correction.wasAdjusted) {
                if correction.points.count < EqualizerPoint.limit {
                    correction.points.append(point)
                } else {
                    correction.filtersLeftOut += 1
                }
            } else {
                correction.linesLeftOut += 1
            }
        }
        if text.allSatisfy(\.isWhitespace) { throw Problem.empty }
        if correction.points.isEmpty { throw Problem.noFilters }
        correction.preamp = Float(preamp)
        return correction
    }

    static func write(preamp: Float, points: [EqualizerPoint]) -> String {
        let lines = points.enumerated().map { index, point in
            let gain = point.kind.hasGain ? " Gain \(point.gain) dB" : ""
            return "Filter \(index + 1): \(point.isEnabled ? "ON" : "OFF") \(name(of: point.kind)) Fc \(point.frequency) Hz\(gain) Q \(point.q)"
        }
        return (["Preamp: \(preamp) dB"] + lines).joined(separator: "\n") + "\n"
    }

    private static func name(of kind: EqualizerPoint.Kind) -> String {
        switch kind {
        case .bell: "PK"
        case .lowShelf: "LSC"
        case .highShelf: "HSC"
        case .lowCut: "HPQ"
        case .highCut: "LPQ"
        case .notch: "NO"
        }
    }

    private static func kind(named name: String) -> EqualizerPoint.Kind? {
        switch name {
        case "pk", "peq": .bell
        case "ls", "lsc": .lowShelf
        case "hs", "hsc": .highShelf
        case "hp", "hpq": .lowCut
        case "lp", "lpq": .highCut
        case "no": .notch
        default: nil
        }
    }

    /// UTF-8 or, as older Windows programs save it, UTF-16 or the Western code page.
    private static func text(in data: Data) throws -> String {
        if data.isEmpty { throw Problem.empty }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { throw Problem.notText }
            return text
        }
        if data.contains(where: { $0 < 9 || (14..<32).contains($0) }) { throw Problem.notText }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        guard let text = String(data: body, encoding: .utf8) ?? String(data: body, encoding: .windowsCP1252) else {
            throw Problem.notText
        }
        return text
    }

    /// The words after "Filter 1:", such as: on pk fc 105 hz gain 5.5 db q 0.70
    private static func point(_ words: [String], wasAdjusted: inout Bool) -> EqualizerPoint? {
        guard words.count > 3, words[0] == "on" || words[0] == "off", let kind = kind(named: words[1]) else { return nil }
        func value(after name: String, isFrequency: Bool = false) -> Double? {
            guard let index = words.firstIndex(of: name), index + 1 < words.count else { return nil }
            return number(words[index + 1], isFrequency: isFrequency)
        }
        guard let frequency = value(after: "fc", isFrequency: true), frequency > 0 else { return nil }
        let gain = kind.hasGain ? value(after: "gain") : 0
        guard let gain else { return nil }
        var q: Double
        if words.contains("q") {
            guard let given = value(after: "q"), given > 0 else { return nil }
            q = given
        } else if let octaves = value(after: "oct"), octaves > 0 {
            q = pow(2, octaves / 2) / (pow(2, octaves) - 1)
        } else {
            // What Equalizer APO takes when nothing is said: as steep as it gets without a hump, and a narrow notch.
            q = kind == .notch ? Double(EqualizerPoint.qRange.upperBound) : kind == .bell ? 1 : 0.5.squareRoot()
        }
        let point = EqualizerPoint(kind: kind, frequency: frequency, gain: Float(gain), q: Float(q), isEnabled: words[0] == "on")
        if point.frequency != frequency || point.gain != Float(gain) || point.q != Float(q) { wasAdjusted = true }
        return point
    }

    /// "5.5", "5.5dB", "5,5" and, for a frequency, "1,000". Nothing else that Swift would read as a number ("nan", "inf").
    private static func number(_ word: String, isFrequency: Bool = false) -> Double? {
        var digits = word
        for unit in ["hz", "db"] where digits.hasSuffix(unit) { digits.removeLast(2) }
        if let comma = digits.lastIndex(of: ",") {
            let groupsThousands = digits.contains(".") || (isFrequency && digits.distance(from: comma, to: digits.endIndex) == 4)
            digits = digits.replacingOccurrences(of: ",", with: groupsThousands ? "" : ".")
        }
        guard let value = Double(digits), value.isFinite else { return nil }
        return value
    }
}
