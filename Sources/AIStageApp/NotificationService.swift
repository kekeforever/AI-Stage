#if os(macOS)
import AppKit
import Foundation
import UserNotifications
import AIStageCore

/// Delivers optional macOS user notifications and subtle alert sounds when background AI agents finish or request review.
/// Safely degrades when running as an unbundled CLI binary (`swift run`).
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    var onSelectApp: ((UUID) -> Void)?
    private var requestedAuthorization = false

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
            && Bundle.main.bundleIdentifier != nil
    }

    func configureIfAvailable() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermissionIfNeeded() {
        guard isBundledApp, !requestedAuthorization else { return }
        requestedAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notify(_ alert: TransitionAlert, enabled: Bool, playSound: Bool) {
        if playSound {
            let soundName = alert.workState == .awaitingReview ? "Glass" : "Pop"
            NSSound(named: NSSound.Name(soundName))?.play()
        }
        guard enabled, isBundledApp else { return }
        requestPermissionIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.userInfo = ["appID": alert.appID.uuidString]
        if playSound {
            content.sound = .default
        }

        let request = UNNotificationRequest(
            identifier: "aistage.\(alert.appID.uuidString).\(alert.workState.rawValue)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let raw = response.notification.request.content.userInfo["appID"] as? String,
           let id = UUID(uuidString: raw) {
            DispatchQueue.main.async { [weak self] in
                self?.onSelectApp?(id)
            }
        }
        completionHandler()
    }
}
#endif
