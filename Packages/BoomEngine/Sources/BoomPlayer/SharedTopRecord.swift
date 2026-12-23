import Foundation

/// One device's own "My Top 100", as it is written into the description of the account's playlist.
struct TopRecord: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var id: String
        var plays: Int
    }

    /// Random letters and digits; says nothing about the device or its owner.
    var device: String
    /// Seconds since 1970 of the last change, always rising.
    var version: Int
    /// Most played first, and among equals the most recently played first.
    var songs: [Entry]
    /// Songs kept out of the list on every device.
    var out: [String]

    var isEmpty: Bool { songs.isEmpty && out.isEmpty }

    func hasSameContent(as other: TopRecord) -> Bool { songs == other.songs && out == other.out }

    static let maxSongs = 100
    static let maxOut = 40
    static let maxLength = 1600

    /// A record cut to what one may hold. First go the songs that are not in `list`, the fewest plays first, then songs from
    /// the end of `list`; kept-out songs only when there is no room for one song.
    /// - Parameters:
    ///   - limit: The most characters its text may have.
    ///   - list: The devices' list with this record in full. Empty: songs go from the end.
    init(device: String, version: Int, songs: [Entry], out: [String], limit: Int = Self.maxLength, list: [Entry] = []) {
        self.device = device
        self.version = version
        self.songs = Array(songs.prefix(Self.maxSongs))
        self.out = Array(out.prefix(Self.maxOut))
        // Counted with the version it is written with, so that the list made from it before is the one written.
        var length = text.utf8.count + max(0, 10 - String(version).count)
        guard length > limit else { return }
        let place = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let songs = self.songs
        var group = Dictionary(grouping: songs, by: \.plays).mapValues(\.count)
        var gone = Set<String>()
        for (_, song) in songs.enumerated().sorted(by: {
            (place[$0.element.id] ?? .max, $0.offset) > (place[$1.element.id] ?? .max, $1.offset)
        }) where length > limit {
            gone.insert(song.id)
            group[song.plays, default: 1] -= 1
            length -= 11 + (group[song.plays] == 0 ? " \(song.plays)=".count : 0)
        }
        self.songs.removeAll { gone.contains($0.id) }
        while length > limit, !self.out.isEmpty {
            self.out.removeLast()
            length -= 11 + (self.out.isEmpty ? " 0=".count : 0)
        }
    }

    // MARK: Text

    /// `device k3J9xQ2a 1766430000 0=<ids> 12=<ids> 7=<id> sum 9f3a01bc`. Ids are 11 characters each, so they need
    /// nothing between them. No character that a service turns into a link.
    var text: String {
        let words = self.words
        return (words + ["sum", Self.checksum(words)]).joined(separator: " ")
    }

    private var words: [String] {
        var words = ["device", device, String(version)]
        if !out.isEmpty { words.append("0=" + out.joined()) }
        var index = 0
        while index < songs.count {
            let plays = songs[index].plays
            let group = songs[index...].prefix { $0.plays == plays }
            words.append("\(plays)=" + group.map(\.id).joined())
            index += group.count
        }
        return words
    }

    /// Reads one record's words back, from "device" to its checksum. Nil unless every one of them is as it was written.
    init?(words: [String]) {
        guard words.count >= 5, words[0] == "device", words[words.count - 2] == "sum",
              words[words.count - 1] == Self.checksum(Array(words.dropLast(2))),
              (1...16).contains(words[1].count), words[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let version = Int(words[2]), (0...Self.maxVersion).contains(version) else { return nil }
        var songs: [Entry] = []
        var out: [String] = []
        var seen = Set<String>()
        for word in words[3..<(words.count - 2)] {
            guard let equals = word.firstIndex(of: "="), let plays = Int(word[..<equals]),
                  (0...Self.maxPlays).contains(plays), let ids = Self.ids(word[word.index(after: equals)...]),
                  ids.allSatisfy({ seen.insert($0).inserted }) else { return nil }
            if plays == 0 { out += ids } else { songs += ids.map { Entry(id: $0, plays: plays) } }
        }
        guard songs.count <= Self.maxSongs, out.count <= Self.maxOut else { return nil }
        device = words[1]
        self.version = version
        self.songs = songs
        self.out = out
    }

    /// Keeps sums of plays, and the version after the newest one, far from overflowing.
    static let maxPlays = 1_000_000_000
    private static let maxVersion = 1_000_000_000_000

    private static func ids(_ text: Substring) -> [String]? {
        let characters = Array(text)
        guard !characters.isEmpty, characters.count.isMultiple(of: 11) else { return nil }
        let ids = stride(from: 0, to: characters.count, by: 11).map { String(characters[$0..<($0 + 11)]) }
        return ids.allSatisfy(isVideoID) ? ids : nil
    }

    static func isVideoID(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// FNV-1a: it finds damage, it does not keep anybody out.
    private static func checksum(_ words: [String]) -> String {
        let hash = words.joined(separator: " ").utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 8 - hex.count) + hex
    }
}

/// The description of the account's playlist: a sentence for a person, the marker that says the playlist is ours, and
/// one record per device.
enum SharedTopText {
    static let intro = "BoomBoom keeps this list the same on your devices. Please leave the lines below as they are."
    private static let marker = "BoomBoomTop100"
    private static let format = 1

    // shortcut: the text holds six devices (the writer and the five newest others), because the service takes 5,000
    // characters. A second playlist for more text when somebody uses a seventh device every day.
    static let maxOthers = 5
    static let maxLength = 4900
    /// Room every device leaves free, enough for the record of a new one without songs. Seeing its name there, the others
    /// make room at their next look.
    static let newcomer = 50

    /// The most characters this device's record may have beside the others': an even share, and never more than they leave.
    static func room(beside others: [TopRecord]) -> Int {
        let all = maxLength - newcomer - write([]).utf8.count
        let free = all - others.reduce(0) { $0 + $1.text.utf8.count + 1 } - 1
        return min(TopRecord.maxLength, all / (others.count + 1) - 1, free)
    }

    static func write(_ records: [TopRecord]) -> String {
        ([intro, "", "\(marker) \(format)"] + records.sorted { $0.device < $1.device }.map(\.text)).joined(separator: "\n")
    }

    /// Whether a playlist with this description is the one the app keeps.
    static func isOurs(_ description: String?) -> Bool {
        words(description).contains(marker)
    }

    /// True for a text a later version of the app wrote in a way this one does not know: it must stay as it is.
    static func isNewer(_ description: String?) -> Bool {
        let words = words(description)
        guard let index = words.firstIndex(of: marker), words.indices.contains(index + 1),
              let number = Int(words[index + 1]) else { return false }
        return number > format
    }

    /// The records that are whole, the newest of each device. Any white space may stand between the words.
    static func read(_ description: String?) -> [TopRecord] {
        let words = words(description)
        guard let start = words.firstIndex(of: marker) else { return [] }
        var records: [TopRecord] = []
        var current: [String] = []
        for word in words[(start + 1)...] {
            if word == "device" { current = [] }
            current.append(word)
            if current.count >= 2, current[current.count - 2] == "sum" {
                if let record = TopRecord(words: current) { records.append(record) }
                current = []
            }
        }
        return newest(records)
    }

    /// The newest record of each device, newest first.
    static func newest(_ records: [TopRecord]) -> [TopRecord] {
        var newest: [String: TopRecord] = [:]
        for record in records where record.version > newest[record.device]?.version ?? -1 { newest[record.device] = record }
        return newest.values.sorted { ($1.version, $0.device) < ($0.version, $1.device) }
    }

    private static func words(_ description: String?) -> [String] {
        (description ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    }
}

/// The shared list, from the records and nothing else, so that every device with the same records has the same list.
enum SharedTopMerge {
    /// Plays summed over the records, without the songs any record keeps out; most plays first, then the best place in
    /// any record, then the id.
    /// - Parameter letIn: Songs that stay although a record keeps them out: the ones the listener downloaded by
    ///   themselves on this device. Empty for everything that is written into the account.
    static func list(_ records: [TopRecord], letIn: Set<String> = []) -> [TopRecord.Entry] {
        let out = Set(records.flatMap(\.out)).subtracting(letIn)
        var plays: [String: Int] = [:]
        var place: [String: Int] = [:]
        for record in records {
            for (index, song) in record.songs.enumerated() where !out.contains(song.id) {
                plays[song.id, default: 0] += song.plays
                place[song.id] = min(place[song.id] ?? .max, index)
            }
        }
        return plays.map { TopRecord.Entry(id: $0.key, plays: $0.value) }.sorted { a, b in
            (b.plays, place[a.id] ?? 0, a.id) < (a.plays, place[b.id] ?? 0, b.id)
        }.prefix(TopRecord.maxSongs).map { $0 }
    }
}
