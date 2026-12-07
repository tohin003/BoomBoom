import Foundation
import UserNotifications

/// Tells the listener, by a local notification, that this build is about to stop opening, so it can be rebuilt from
/// the Mac in time. The decision is `BuildExpiry.reminderDue`; this only asks permission and hands it to the system.
public enum BuildExpiryReminder {
    /// One fixed identifier: setting a reminder again replaces the pending one, so never two are waiting.
    static let identifier = "build-expiry"
    /// The end date a reminder was last set for, stored as a `Date`.
    static let defaultsKey = "buildExpiryReminderSetFor"

    /// Called at every launch. Does nothing without a profile (simulator, previews) and asks no permission then.
    public static func sync() async {
        guard let end = BuildExpiry.expirationDate() else { return }
        let defaults = UserDefaults.standard
        let center = UNUserNotificationCenter.current()
        center.delegate = Presenter.shared
        guard await mayNotify(center) else { return }
        // Read after the prompt, which can sit unanswered for hours.
        let now = Date.now
        guard let due = BuildExpiry.reminderDue(
            end: end, now: now, lastSetFor: defaults.object(forKey: defaultsKey) as? Date)
        else { return }

        let content = UNMutableNotificationContent()
        content.title = "This BoomBoom build is about to expire"
        content.body = "It stops opening on \(format(end)). "
            + "Unlock the iPhone near your Mac so it can renew, or rebuild it from the Mac."
        content.sound = .default
        // The system wants a positive interval; a reminder that is due already comes up a few seconds from now.
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(due.timeIntervalSince(now), BuildExpiry.lateDelay), repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            defaults.set(end, forKey: defaultsKey)
        } catch {
            // Not remembered, so the next launch tries again.
        }
    }

    /// True when the listener has refused notifications for the app.
    public static func isRefused() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// An end or reminder moment in the phone's own format.
    public static func format(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// Asks once, with the system's own prompt; a refusal is final.
    private static func mayNotify(_ center: UNUserNotificationCenter) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .denied: false
        default: true
        }
    }

    /// Lets a reminder that comes due while the app is on screen still appear as a banner.
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
        static let shared = Presenter()

        func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            [.banner, .sound]
        }
    }
}
