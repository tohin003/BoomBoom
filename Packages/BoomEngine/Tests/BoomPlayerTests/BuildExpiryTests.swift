import Foundation
import Testing
@testable import BoomPlayer

/// A fixed calendar and time zone, so the night rule does not depend on the machine running the tests.
private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
    return calendar
}()

/// December 2026 on that calendar.
private func december(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
    calendar.date(from: DateComponents(
        year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second)) ?? .distantPast
}

@Suite struct BuildExpiryTests {
    private func due(end: Date, now: Date, lastSetFor: Date? = nil) -> Date? {
        BuildExpiry.reminderDue(end: end, now: now, lastSetFor: lastSetFor, calendar: calendar)
    }

    @Test func daytimeMarkIsExactly24HoursBefore() {
        let end = december(13, 14, 30)
        #expect(due(end: end, now: december(10, 9, 0)) == december(12, 14, 30))
    }

    @Test func nightMarkGives21OClockBeforeIt() {
        // Sun 13 Dec 02:08: the mark is Sat 12 Dec 02:08, so the reminder is Fri 11 Dec 21:00.
        #expect(due(end: december(13, 2, 8), now: december(8, 12, 0)) == december(11, 21, 0))
        // A late-evening mark is the same evening.
        #expect(due(end: december(13, 23, 15), now: december(8, 12, 0)) == december(12, 21, 0))
    }

    @Test func markExactlyAt22IsNight() {
        #expect(due(end: december(13, 22, 0), now: december(8, 12, 0)) == december(12, 21, 0))
        #expect(due(end: december(13, 21, 59, 59), now: december(8, 12, 0)) == december(12, 21, 59, 59))
    }

    @Test func markExactlyAt08IsDaytime() {
        #expect(due(end: december(13, 8, 0), now: december(8, 12, 0)) == december(12, 8, 0))
        #expect(due(end: december(13, 7, 59, 59), now: december(8, 12, 0)) == december(11, 21, 0))
    }

    @Test func passedAndNeverSetIsNow() {
        let end = december(13, 14, 30)
        let now = december(13, 1, 0)
        #expect(due(end: end, now: now) == now)
        // A reminder set for an earlier build does not count.
        #expect(due(end: end, now: now, lastSetFor: december(6, 14, 30)) == now)
    }

    @Test func passedAndAlreadySetIsNothing() {
        let end = december(13, 14, 30)
        #expect(due(end: end, now: december(13, 1, 0), lastSetFor: end) == nil)
    }

    @Test func notYetDueAndAlreadySetIsNothing() {
        let end = december(13, 14, 30)
        #expect(due(end: end, now: december(10, 9, 0), lastSetFor: end) == nil)
    }

    @Test func endedIsNothing() {
        let end = december(13, 14, 30)
        #expect(due(end: end, now: december(13, 15, 0)) == nil)
        #expect(due(end: end, now: end) == nil)
    }

    @Test func rebuildGivesANewDate() {
        let old = december(13, 14, 30)
        let rebuilt = december(20, 14, 30)
        let now = december(12, 15, 0)
        #expect(due(end: old, now: now, lastSetFor: old) == nil)
        #expect(due(end: rebuilt, now: now, lastSetFor: old) == december(19, 14, 30))
    }

    @Test func expiryIsReadFromASignedProfile() throws {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["ExpirationDate": expiry, "Name": "x"], format: .xml, options: 0)
        var blob = Data([0x30, 0x82, 0x0A, 0xFF, 0x06, 0x09, 0x2A])
        blob.append(plist)
        blob.append(Data([0x00, 0x31, 0x82, 0x01]))
        #expect(BuildExpiry.expirationDate(inProfile: blob) == expiry)
    }

    @Test func expiryIsNilWithoutAPropertyList() {
        #expect(BuildExpiry.expirationDate(inProfile: Data([1, 2, 3])) == nil)
    }
}
