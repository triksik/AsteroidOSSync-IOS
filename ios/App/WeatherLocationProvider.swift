// SPDX-License-Identifier: GPL-3.0-or-later

import CoreLocation
import Combine
import Foundation

enum WeatherLocationError: LocalizedError {
    case permissionDenied
    case unavailable
    case requestInProgress
    case timedOut

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Allow location access to fetch weather for your watch."
        case .unavailable:
            "Your current location is unavailable. Try again when location services are available."
        case .requestInProgress:
            "A location request is already in progress."
        case .timedOut:
            "Finding your location timed out. Try again, or enter coordinates manually."
        }
    }
}

/// Requests a single location fix only when automatic weather sync needs it.
/// Every request resolves — success, error, timeout, or cancellation — so a
/// stuck fix can never wedge weather sync permanently.
@MainActor
final class WeatherLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var timeoutWorkItem: DispatchWorkItem?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func currentLocation() async throws -> CLLocation {
        guard CLLocationManager.locationServicesEnabled() else {
            throw WeatherLocationError.unavailable
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard self.continuation == nil else {
                    continuation.resume(throwing: WeatherLocationError.requestInProgress)
                    return
                }
                self.continuation = continuation
                let timeout = DispatchWorkItem { [weak self] in
                    self?.finish(throwing: WeatherLocationError.timedOut)
                }
                self.timeoutWorkItem = timeout
                DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
                self.requestLocationIfAuthorized()
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(throwing: CancellationError())
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard continuation != nil else { return }
        requestLocationIfAuthorized()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Reject stale cached fixes and very coarse ones; keep waiting for a
        // usable fix until the timeout instead of syncing the wrong city.
        guard let location = locations.last,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= 5_000,
              abs(location.timestamp.timeIntervalSinceNow) <= 10 * 60 else {
            return
        }
        finish(returning: location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // locationUnknown is transient: Core Location keeps trying.
        if let clError = error as? CLError, clError.code == .locationUnknown {
            return
        }
        finish(throwing: error)
    }

    private func requestLocationIfAuthorized() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        case .denied, .restricted:
            finish(throwing: WeatherLocationError.permissionDenied)
        @unknown default:
            finish(throwing: WeatherLocationError.unavailable)
        }
    }

    private func finish(returning location: CLLocation) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: location)
    }

    private func finish(throwing error: Error) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(throwing: error)
    }
}
