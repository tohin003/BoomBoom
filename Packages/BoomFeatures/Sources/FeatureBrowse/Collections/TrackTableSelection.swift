import Foundation

/// The rows picked in a list of songs, by their place in it: a playlist may hold the same song twice.
enum TrackSelection: Equatable, Sendable {
    case none
    /// `anchor` is where a range starts (the last row clicked without shift), `lead` the row the selection last
    /// reached: arrows go on from it.
    case rows(IndexSet, anchor: Int, lead: Int)

    enum Click: Sendable {
        case plain
        /// With command: that row joins or leaves.
        case toggling
        /// With shift: everything from the anchor to that row.
        case extending
    }

    /// Where a row stands in its run of selected rows, which is drawn as one shape.
    struct Run: Equatable, Sendable {
        var startsHere: Bool
        var endsHere: Bool
    }

    var rows: IndexSet {
        if case .rows(let rows, _, _) = self { return rows }
        return []
    }

    func run(at row: Int) -> Run? {
        let rows = rows
        guard rows.contains(row) else { return nil }
        return Run(startsHere: !rows.contains(row - 1), endsHere: !rows.contains(row + 1))
    }

    /// What a menu opened on `row` is about: the whole selection when the row belongs to it, else that row alone.
    func targets(of row: Int) -> IndexSet {
        let rows = rows
        return rows.contains(row) ? rows : IndexSet(integer: row)
    }

    func clicked(_ row: Int, _ click: Click) -> TrackSelection {
        switch (click, self) {
        case (.plain, _), (.extending, .none), (.toggling, .none):
            return .rows(IndexSet(integer: row), anchor: row, lead: row)
        case (.toggling, .rows(var rows, _, _)):
            if rows.contains(row) { rows.remove(row) } else { rows.insert(row) }
            return rows.isEmpty ? .none : .rows(rows, anchor: row, lead: row)
        case (.extending, .rows(var rows, let anchor, let lead)):
            // The range is drawn anew from its anchor; rows picked outside it stay.
            rows.remove(integersIn: min(anchor, lead)...max(anchor, lead))
            rows.insert(integersIn: min(anchor, row)...max(anchor, row))
            return .rows(rows, anchor: anchor, lead: row)
        }
    }

    /// An arrow key: one row down (1) or up (-1) in a list of `count`; with shift the range follows.
    func moved(by step: Int, extending: Bool, count: Int) -> TrackSelection {
        guard count > 0 else { return .none }
        guard case .rows(_, _, let lead) = self else {
            return clicked(step > 0 ? 0 : count - 1, .plain)
        }
        return clicked(min(max(lead + step, 0), count - 1), extending ? .extending : .plain)
    }

    static func all(of count: Int) -> TrackSelection {
        count > 0 ? .rows(IndexSet(0..<count), anchor: 0, lead: count - 1) : .none
    }

    /// The same songs selected after the list changed under them. More songs at the end change nothing; in a list
    /// sorted anew, or with songs gone, each selected song is looked for again (the second of two equal ones stays the
    /// second), and those gone leave the selection.
    func following(from old: [String], to new: [String]) -> TrackSelection {
        guard case .rows(let rows, let anchor, let lead) = self, !new.starts(with: old) else { return self }
        var places: [Entry: Int] = [:]
        for (place, entry) in Self.entries(new).enumerated() { places[entry] = place }
        let entries = Self.entries(old)
        func place(_ row: Int) -> Int? { entries.indices.contains(row) ? places[entries[row]] : nil }
        let kept = IndexSet(rows.compactMap(place))
        guard let first = kept.first, let last = kept.last else { return .none }
        return .rows(kept, anchor: place(anchor) ?? first, lead: place(lead) ?? last)
    }

    /// A song and which of its appearances in the list this is.
    private struct Entry: Hashable {
        var id: String
        var turn: Int
    }

    private static func entries(_ ids: [String]) -> [Entry] {
        var turns: [String: Int] = [:]
        return ids.map { id in
            turns[id, default: 0] += 1
            return Entry(id: id, turn: turns[id, default: 0])
        }
    }
}
