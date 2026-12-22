@testable import FeatureBrowse
import Foundation
import Testing

/// How a selection of songs answers clicks, keys and a list that changes under it.
struct TrackSelectionTests {
    private func rows(_ rows: Int...) -> IndexSet { IndexSet(rows) }

    @Test func aClickSelectsThatRowAlone() {
        let selection = TrackSelection.none.clicked(4, .plain).clicked(7, .plain)
        #expect(selection == .rows(rows(7), anchor: 7, lead: 7))
    }

    @Test func shiftDrawsTheRangeAnewFromItsAnchor() {
        let down = TrackSelection.none.clicked(4, .plain).clicked(7, .extending)
        #expect(down.rows == rows(4, 5, 6, 7))
        #expect(down.clicked(2, .extending).rows == rows(2, 3, 4))
        #expect(TrackSelection.none.clicked(3, .extending).rows == rows(3))
    }

    @Test func commandAddsAndTakesAwayOneRow() {
        let two = TrackSelection.none.clicked(1, .plain).clicked(5, .toggling)
        #expect(two.rows == rows(1, 5))
        // A range after it starts there, and the row picked before stays.
        #expect(two.clicked(7, .extending).rows == rows(1, 5, 6, 7))
        #expect(two.clicked(5, .toggling).rows == rows(1))
        #expect(TrackSelection.none.clicked(1, .plain).clicked(1, .toggling) == .none)
    }

    @Test func arrowsMoveAndStopAtTheEnds() {
        #expect(TrackSelection.none.moved(by: 1, extending: false, count: 9).rows == rows(0))
        #expect(TrackSelection.none.moved(by: -1, extending: false, count: 9).rows == rows(8))
        let last = TrackSelection.none.clicked(8, .plain)
        #expect(last.moved(by: 1, extending: false, count: 9) == last)
        #expect(last.moved(by: -1, extending: false, count: 9).rows == rows(7))
        #expect(TrackSelection.none.moved(by: 1, extending: false, count: 0) == .none)
    }

    @Test func shiftAndArrowsGrowAndShrinkTheRange() {
        let three = TrackSelection.none.clicked(3, .plain)
            .moved(by: 1, extending: true, count: 9).moved(by: 1, extending: true, count: 9)
        #expect(three.rows == rows(3, 4, 5))
        #expect(three.moved(by: -1, extending: true, count: 9).rows == rows(3, 4))
        #expect(three.moved(by: 1, extending: false, count: 9).rows == rows(6))
    }

    @Test func aMenuIsAboutTheWholeSelectionOnlyFromInsideIt() {
        let two = TrackSelection.none.clicked(1, .plain).clicked(5, .toggling)
        #expect(two.targets(of: 5) == rows(1, 5))
        #expect(two.targets(of: 3) == rows(3))
    }

    @Test func neighboursAreDrawnAsOneShape() {
        let range = TrackSelection.none.clicked(4, .plain).clicked(6, .extending)
        #expect(range.run(at: 4) == .init(startsHere: true, endsHere: false))
        #expect(range.run(at: 5) == .init(startsHere: false, endsHere: false))
        #expect(range.run(at: 6) == .init(startsHere: false, endsHere: true))
        #expect(range.run(at: 7) == nil)
    }

    @Test func moreSongsLoadingLeaveItAlone() {
        let selection = TrackSelection.none.clicked(1, .plain).clicked(2, .extending)
        #expect(selection.following(from: ["a", "b", "a"], to: ["a", "b", "a", "b", "c"]) == selection)
    }

    @Test func itFollowsItsSongsWhenTheListChanges() {
        // The second "a" and "c" are selected; "b" goes and the rest is sorted anew.
        let selection = TrackSelection.none.clicked(2, .plain).clicked(3, .toggling)
        #expect(selection.following(from: ["a", "b", "a", "c"], to: ["c", "a", "a"]) == .rows(rows(0, 2), anchor: 0, lead: 0))
        #expect(selection.following(from: ["a", "b", "a", "c"], to: ["b", "a"]) == .none)
        // The row a range starts from is gone: it starts from what is left.
        let gone = TrackSelection.none.clicked(0, .plain).clicked(1, .extending)
        #expect(gone.following(from: ["a", "b"], to: ["b"]) == .rows(rows(0), anchor: 0, lead: 0))
    }

    #if os(macOS)
    /// Columns fill the width they are given, and a narrow page never makes them ask for more.
    @Test func columnsShareTheWidth() {
        var columns = TrackColumns(
            isWide: true, lead: .cover, showsArtist: true, showsAlbum: true, detail: .init(kind: .plays, width: 72))
        for width in [700.0, 940, 1470] {
            let widths = columns.widths(in: width)
            #expect(widths.count == 7)
            let whole = widths.reduce(0, +) + TrackColumns.gap * 6
            #expect(whole <= width && whole > width - 4)
        }
        #expect(columns.widths(in: 0).allSatisfy { $0 >= 0 })
        columns.isWide = false
        #expect(columns.widths(in: 400).count == 4)
    }

    /// The place the arrows scroll to counts every group's heading before the row.
    @Test func aRowsPlaceCountsTheHeadingsBeforeIt() {
        let columns = TrackColumns(isWide: true, lead: .cover, showsArtist: true, showsAlbum: false, detail: nil)
        let plain = TrackTableShape(columns: columns, groups: [], count: 10)
        #expect(plain.frame(of: 0) == CGRect(x: 0, y: 0, width: 1, height: 68))
        #expect(plain.frame(of: 3).minY == 120)
        let days = TrackTableShape(columns: columns, groups: [.init(title: "Today", count: 2), .init(title: "Yesterday", count: 3)], count: 5)
        #expect(days.frame(of: 2).minY == 160.0)
        #expect(days.frame(of: 4) == CGRect(x: 0, y: 240, width: 1, height: 120))
    }
    #endif
}
