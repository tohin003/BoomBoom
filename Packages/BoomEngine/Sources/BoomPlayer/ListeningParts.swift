import BoomModels
import Foundation

/// What was played with one of the listener's accounts: the counts, the songs kept out, and what is known of the list in it.
struct ListeningPart: Codable, Equatable, Sendable, Identifiable {
    enum Owner: Codable, Equatable, Sendable {
        /// Counted before any sign-in: the first account that signs in gets it.
        case nobody
        /// Signed in to this browser profile, its handle not known (yet).
        case profile(String)
        /// The account with this handle, and the browser profile it is signed in to. Nil while it is signed out.
        case handle(String, profile: String?)
        /// An account that signed out before its handle was known. No later one can be told to be the same.
        case gone
    }

    /// Also the id of the collection its songs are kept in on this device.
    let id: String
    var owner: Owner
    /// Every song counted, most recently played first.
    var listens: [Listen] = []
    var keptOut: Set<String> = []
    var shared = SharedTop()

    /// Past this many songs, the least played (oldest first) are forgotten.
    static let mostListens = 2000

    mutating func forgetSurplus() {
        guard listens.count > Self.mostListens else { return }
        let forgotten = Set(
            listens.sorted { ($0.plays, $0.lastPlayed) < ($1.plays, $1.lastPlayed) }
                .prefix(listens.count - Self.mostListens).map(\.id))
        listens.removeAll { forgotten.contains($0.id) }
    }

    /// Adds what was counted before the account turned out to be this one.
    fileprivate mutating func add(_ other: ListeningPart) {
        var counted = Dictionary(listens.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for listen in other.listens {
            guard let mine = counted[listen.id] else {
                counted[listen.id] = listen
                continue
            }
            var sum = listen.lastPlayed > mine.lastPlayed ? listen : mine
            sum.plays = mine.plays + listen.plays
            counted[listen.id] = sum
        }
        listens = counted.values.sorted { ($1.lastPlayed, $0.id) < ($0.lastPlayed, $1.id) }
        forgetSurplus()
        keptOut.formUnion(other.keptOut)
    }
}

extension ListeningPart {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        owner = try values.decode(Owner.self, forKey: .owner)
        listens = try values.decode([Listen].self, forKey: .listens)
        keptOut = try values.decode(Set<String>.self, forKey: .keptOut)
        // What cannot be read here is read from the account again; it must never cost the counts.
        shared = (try? values.decode(SharedTop.self, forKey: .shared)) ?? SharedTop()
    }
}

/// The part that is shown and counted in, and the other accounts' parts. Changes hands only in `follow`.
struct ListeningBook: Codable, Equatable, Sendable {
    private(set) var part: ListeningPart
    private(set) var others: [ListeningPart] = []

    init(_ part: ListeningPart) { self.part = part }

    /// Changes the part with this id. One that is gone by now stays gone.
    mutating func change(_ id: String, _ change: (inout ListeningPart) -> Void) {
        if part.id == id {
            change(&part)
        } else if let index = others.firstIndex(where: { $0.id == id }) {
            change(&others[index])
        }
    }

    /// Turns to the part of the account that is active now. Without one, the last account's part stays.
    /// - Parameters:
    ///   - accounts: Every signed-in account.
    ///   - left: The browser profiles that were signed out since the last call.
    /// - Returns: The ids of parts that were added to another one.
    mutating func follow(_ accounts: [SessionAccount], left: Set<String>) -> [String] {
        var parts = [part] + others
        var current = part.id
        var added: [String] = []
        for index in parts.indices {
            switch parts[index].owner {
            case .profile(let profile) where left.contains(profile): parts[index].owner = .gone
            case .handle(let handle, let profile?) where left.contains(profile):
                parts[index].owner = .handle(handle, profile: nil)
            default: break
            }
        }
        for account in accounts {
            guard let handle = account.handle else { continue }
            for index in parts.indices {
                if case .handle(let other, account.id) = parts[index].owner, other != handle {
                    parts[index].owner = .handle(other, profile: nil)
                }
            }
            guard let index = parts.firstIndex(where: { $0.owner == .profile(account.id) }) else { continue }
            if let known = parts.firstIndex(where: { $0.isOf(handle) }) {
                parts[known].add(parts[index])
                if current == parts[index].id { current = parts[known].id }
                added.append(parts.remove(at: index).id)
            } else {
                parts[index].owner = .handle(handle, profile: account.id)
            }
        }
        if let active = accounts.first(where: \.isActive) {
            let index = parts.firstIndex { active.handle.map($0.isOf) ?? $0.isSignedIn(to: active.id) }
                ?? parts.firstIndex { $0.owner == .nobody }
                ?? {
                    parts.append(ListeningPart(id: ListeningStore.topCollectionID + "." + SharedTop.newDevice(), owner: .nobody))
                    return parts.count - 1
                }()
            if let handle = active.handle {
                parts[index].owner = .handle(handle, profile: active.id)
            } else if parts[index].owner == .nobody {
                parts[index].owner = .profile(active.id)
            }
            current = parts[index].id
        }
        let index = parts.firstIndex { $0.id == current } ?? 0
        part = parts.remove(at: index)
        others = parts
        return added
    }
}

private extension ListeningPart {
    func isOf(_ handle: String) -> Bool {
        if case .handle(handle, _) = owner { true } else { false }
    }

    func isSignedIn(to profile: String) -> Bool {
        switch owner {
        case .profile(profile), .handle(_, profile: profile): true
        default: false
        }
    }
}

private extension SessionAccount {
    /// Nil while it is not known, and for an account without one.
    var handle: String? { account?.handle.flatMap { $0.isEmpty ? nil : $0 } }
}
