// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import SwiftUI
import UserNotifications

@main
struct AsteroidOSSyncApp: App {
    @StateObject private var bluetooth: AsteroidBluetoothClient
    private let phoneFinder: PhoneFinderNotifications

    init() {
        let client = AsteroidBluetoothClient()
        _bluetooth = StateObject(wrappedValue: client)
        // Find-my-phone is wired at app level, not in a SwiftUI view: a BLE
        // wake from suspension may never run view updates, which is exactly
        // when the alert matters.
        phoneFinder = PhoneFinderNotifications(bluetooth: client)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(bluetooth: bluetooth)
        }
    }
}

/// Turns the watch's find-phone feedback event into a local notification.
/// Permission is requested when the watch first reports the feedback
/// characteristic, not at launch before any watch is paired.
@MainActor
final class PhoneFinderNotifications: NSObject, UNUserNotificationCenterDelegate {
    private var cancellables: Set<AnyCancellable> = []

    init(bluetooth: AsteroidBluetoothClient) {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        bluetooth.$phoneFinderAvailable
            .filter { $0 }
            .sink { [weak self] _ in self?.enableIfNeeded() }
            .store(in: &cancellables)
        bluetooth.$phoneFinderRequestID
            .compactMap { $0 }
            .sink { [weak self] _ in self?.playAlert() }
            .store(in: &cancellables)
    }

    private func enableIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    private func playAlert() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Find my phone"
            content.body = "Your AsteroidOS watch is looking for you."
            content.sound = .default
            // Time-sensitive would need an entitlement free-account signing
            // may not grant; the default level is the honest ceiling here.
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                               willPresent notification: UNNotification,
                               withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
