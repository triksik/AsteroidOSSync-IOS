// SPDX-License-Identifier: GPL-3.0-only

import CoreLocation
import Combine
import Foundation

enum WeatherLocationError: LocalizedError {
    case permissionDenied
    case unavailable
    case requestInProgress

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Allow location access to fetch weather for your watch."
        case .unavailable:
            "Your current location is unavailable. Try again when location services are available."
        case .requestInProgress:
            "A location request is already in progress."
        }
    }
}

/// Requests a single location fix only when automatic weather sync needs it.
final class WeatherLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func currentLocation() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            guard self.continuation == nil else {
                continuation.resume(throwing: WeatherLocationError.requestInProgress)
                return
            }
            self.continuation = continuation
            requestLocationIfAuthorized()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard continuation != nil else { return }
        requestLocationIfAuthorized()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, location.horizontalAccuracy >= 0 else {
            finish(throwing: WeatherLocationError.unavailable)
            return
        }
        finish(returning: location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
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
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: location)
    }

    private func finish(throwing error: Error) {
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(throwing: error)
    }
}

