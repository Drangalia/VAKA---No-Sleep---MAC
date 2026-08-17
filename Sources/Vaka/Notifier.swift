import Foundation
import AppKit
import UserNotifications

/// User-visible alerts for events that would otherwise be silent (battery
/// auto-disarm, failed crash recovery).
///
/// Two things make this less straightforward than it looks:
///
/// 1. `UNUserNotificationCenter.current()` traps rather than throws when the
///    process is not a Launch Services-registered bundle, so every entry point
///    is gated on actually running from an `.app`.
/// 2. Notification authorization can simply be refused — by the user, or by
///    macOS for an ad-hoc-signed bundle whose identity changes each build.
///    Phase 4c requires the battery auto-disarm not be silent, so anything
///    marked `critical` falls back to a modal alert, which needs no permission.
@MainActor
enum Notifier {

    private static let isBundled: Bool = {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }()

    /// `nil` until the authorization request comes back.
    private static var authorized: Bool?
    private static var didRequestAuthorization = false

    static func prepare() {
        guard isBundled, !didRequestAuthorization else { return }
        didRequestAuthorization = true
        Task { @MainActor in
            // Asking from applicationDidFinishLaunching can come back
            // "Notifications are not allowed for this application" simply because
            // the app is not registered yet. Let launch settle first.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await requestAuthorization()
        }
    }

    private static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            authorized = granted
            let settings = await center.notificationSettings()
            Log.write("notifications granted=\(granted) "
                      + "authorizationStatus=\(settings.authorizationStatus.rawValue)")
            if !granted {
                Log.write("critical events will fall back to a modal alert")
            }
        } catch {
            authorized = false
            Log.write("notification authorization failed — \(error.localizedDescription); "
                      + "critical events will fall back to a modal alert")
        }
    }

    /// - Parameter critical: escalate to a modal alert when a banner cannot be
    ///   delivered. Reserve it for states the user must not miss.
    static func post(title: String, body: String, critical: Bool = false) {
        Log.write("\(title) — \(body)")

        guard isBundled else {
            if critical { showAlert(title: title, body: body) }
            return
        }

        if critical, authorized != true {
            showAlert(title: title, body: body)
            return
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body

        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard let error else { return }
            Task { @MainActor in
                Log.write("could not post notification — \(error.localizedDescription)")
                if critical { showAlert(title: title, body: body) }
            }
        }
    }

    /// Always available, no entitlement required. Dispatched async so it never
    /// runs modally inside the state machine that triggered it; the poll timer
    /// lives in the default run loop mode and so is paused, not re-entered,
    /// while this is up.
    private static func showAlert(title: String, body: String) {
        Log.write("banner unavailable — escalating to modal alert: \(title)")
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = body
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
