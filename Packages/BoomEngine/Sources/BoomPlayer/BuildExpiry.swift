import Foundation

/// When this build stops opening (a free Apple ID signs each build for 7 days) and when the listener is reminded.
/// Pure: the scheduling itself is `BuildExpiryReminder`.
public enum BuildExpiry {
    /// How long before the end the reminder is due.
    static let lead: TimeInterval = 24 * 3600
    /// A reminder set because the app was first opened inside the last day comes up this long after the launch.
    static let lateDelay: TimeInterval = 10

    /// When the signing of this build runs out, read from the provisioning profile inside the app. Nil when the app
    /// has no profile (simulator builds).
    public static func expirationDate(in bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expirationDate(inProfile: data)
    }

    /// The profile is a signed blob with a property list in plain text inside; find the list and read its
    /// `ExpirationDate`.
    public static func expirationDate(inProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let plist = data[start.lowerBound..<end.upperBound]
        guard let object = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        return dictionary["ExpirationDate"] as? Date
    }

    /// The moment the reminder belongs at: 24 hours before `end`, or, when that falls at night on the calendar's
    /// clock (from 22:00 up to 08:00), the last 21:00 at or before it.
    public static func reminderMoment(for end: Date, calendar: Calendar = .current) -> Date {
        let mark = end.addingTimeInterval(-lead)
        let hour = calendar.component(.hour, from: mark)
        guard hour >= 22 || hour < 8 else { return mark }
        let day = calendar.startOfDay(for: mark)
        let evening = hour < 8 ? calendar.date(byAdding: .day, value: -1, to: day) : day
        return evening.flatMap { calendar.date(bySettingHour: 21, minute: 0, second: 0, of: $0) } ?? mark
    }

    /// When a reminder is to come up, if at all, given the end of this build, the time now and the end a reminder
    /// was last set for. Nil when the build has ended, or when a reminder for this end was set already, whether its
    /// moment has passed (the system has delivered it) or is still to come (the system still holds it). A moment that
    /// has passed with none set yet is now.
    public static func reminderDue(
        end: Date, now: Date, lastSetFor: Date?, calendar: Calendar = .current
    ) -> Date? {
        guard end > now, lastSetFor != end else { return nil }
        return max(reminderMoment(for: end, calendar: calendar), now)
    }
}
