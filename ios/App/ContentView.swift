// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit
import Photos

struct ContentView: View {
    @ObservedObject var bluetooth: AsteroidBluetoothClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var photoSaveMessage: String?
    @State private var weatherMessage: String?
    @State private var weatherIsLoading = false
    @AppStorage("weatherLatitude") private var weatherLatitude = ""
    @AppStorage("weatherLongitude") private var weatherLongitude = ""
    @State private var weatherAPIKey = WeatherAPIKeyStore.load()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    connectionStatus

                    if bluetooth.connectionState == .connected {
                        batteryRow
                        Button {
                            bluetooth.synchronizeTime()
                        } label: {
                            Label("Sync time now", systemImage: "clock.arrow.circlepath")
                        }
                        Button(role: .destructive) {
                            bluetooth.disconnect()
                        } label: {
                            Label("Disconnect", systemImage: "xmark.circle")
                        }

                        Button {
                            bluetooth.requestScreenshot()
                            photoSaveMessage = nil
                        } label: {
                            Label("Request watch screenshot", systemImage: "camera")
                        }
                        .disabled(!bluetooth.screenshotAvailable || bluetooth.screenshotProgress != nil)

                        if let progress = bluetooth.screenshotProgress {
                            ProgressView("Downloading screenshot", value: progress)
                        }

                        if let error = bluetooth.screenshotError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }

                        if let screenshot = bluetooth.screenshotData,
                           let image = UIImage(data: screenshot) {
                            VStack(alignment: .leading, spacing: 10) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                Button {
                                    saveToPhotos(image)
                                } label: {
                                    Label("Save to Photos", systemImage: "square.and.arrow.down")
                                }
                                if let photoSaveMessage {
                                    Text(photoSaveMessage)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Group {
                            TextField("Latitude", text: $weatherLatitude)
                                .keyboardType(.numbersAndPunctuation)
                            TextField("Longitude", text: $weatherLongitude)
                                .keyboardType(.numbersAndPunctuation)
                            SecureField("OpenWeather API key", text: $weatherAPIKey)
                            Button {
                                Task { await syncWeather() }
                            } label: {
                                Label("Sync five-day weather", systemImage: "cloud.sun")
                            }
                            .disabled(!bluetooth.weatherAvailable || weatherIsLoading ||
                                      weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if weatherIsLoading {
                                ProgressView("Fetching forecast")
                            }
                            if let weatherMessage {
                                Text(weatherMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Watch")
                }

                if bluetooth.connectionState != .connected {
                    Section {
                        if bluetooth.connectionState == .scanning && bluetooth.discoveredWatches.isEmpty {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("Looking for AsteroidOS watches…")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        ForEach(bluetooth.discoveredWatches) { watch in
                            Button {
                                bluetooth.connect(to: watch)
                            } label: {
                                Label(watch.name, systemImage: "applewatch")
                                    .contentShape(Rectangle())
                            }
                            .disabled(bluetooth.connectionState == .connecting)
                        }

                        Button {
                            bluetooth.startScanning()
                        } label: {
                            Label("Scan for watches", systemImage: "magnifyingglass")
                        }
                        .disabled(bluetooth.availability != .poweredOn || bluetooth.connectionState == .connecting)
                    } header: {
                        Text("Nearby watches")
                    } footer: {
                        if bluetooth.availability == .unknown {
                            Text("Starting Bluetooth…")
                        } else if bluetooth.availability == .unavailable {
                            Text("Turn on Bluetooth to find your watch.")
                        } else {
                            Text("Keep your watch nearby and make sure Bluetooth is enabled on it.")
                        }
                    }
                }

                Section {
                    Toggle("Sync time automatically", isOn: $bluetooth.isTimeSyncEnabled)
                } footer: {
                    Text("Time sync runs when the watch connects and when this app returns to the foreground.")
                }

                if case let .failed(message) = bluetooth.connectionState {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } header: {
                        Text("Connection issue")
                    }
                }
            }
            .navigationTitle("AsteroidOS Sync")
            .onChange(of: weatherAPIKey) { WeatherAPIKeyStore.save($0) }
            .onChange(of: scenePhase) { phase in
                if phase == .active, bluetooth.isTimeSyncEnabled, bluetooth.connectionState == .connected {
                    bluetooth.synchronizeTime()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                if bluetooth.isTimeSyncEnabled, bluetooth.connectionState == .connected {
                    bluetooth.synchronizeTime()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)) { _ in
                if bluetooth.isTimeSyncEnabled, bluetooth.connectionState == .connected {
                    bluetooth.synchronizeTime()
                }
            }
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        HStack(spacing: 12) {
            Image(systemName: statusSymbol)
                .font(.title2)
                .foregroundStyle(statusColor)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.headline)
                Text(statusDetail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if bluetooth.connectionState == .connecting {
                ProgressView()
            }
        }
        .padding(.vertical, 4)
    }

    private var batteryRow: some View {
        HStack {
            Label("Watch battery", systemImage: "battery.100percent")
            Spacer()
            if let level = bluetooth.batteryLevel {
                Text("\(level)%")
                    .foregroundStyle(.secondary)
            } else {
                Text("Reading…")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusTitle: String {
        switch bluetooth.connectionState {
        case .idle: "Not connected"
        case .scanning: "Searching"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .failed: "Connection failed"
        }
    }

    private var statusDetail: String {
        switch bluetooth.connectionState {
        case .idle: bluetooth.availability == .poweredOn ? "Choose a nearby watch to connect." : "Bluetooth is unavailable."
        case .scanning: "Searching for a nearby watch."
        case .connecting: "Establishing a Bluetooth connection."
        case .connected: "Your watch is ready to sync."
        case .failed: "Check the watch and try again."
        }
    }

    private var statusSymbol: String {
        switch bluetooth.connectionState {
        case .idle, .failed: "applewatch.slash"
        case .scanning, .connecting: "applewatch.radiowaves.left.and.right"
        case .connected: "applewatch"
        }
    }

    private var statusColor: Color {
        switch bluetooth.connectionState {
        case .idle: .secondary
        case .scanning, .connecting: .blue
        case .connected: .green
        case .failed: .orange
        }
    }

    private func saveToPhotos(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    photoSaveMessage = "Allow photo access in Settings to save the screenshot."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { saved, error in
                DispatchQueue.main.async {
                    photoSaveMessage = saved ? "Saved to Photos." : (error?.localizedDescription ?? "Could not save the screenshot.")
                }
            }
        }
    }

    @MainActor
    private func syncWeather() async {
        weatherIsLoading = true
        defer { weatherIsLoading = false }
        guard let latitude = Double(weatherLatitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              let longitude = Double(weatherLongitude.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            weatherMessage = "Enter latitude and longitude for your weather location."
            return
        }
        weatherMessage = "Getting forecast…"
        do {
            let payload = try await WeatherForecast.fetch(
                latitude: latitude,
                longitude: longitude,
                apiKey: weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            guard bluetooth.sendWeather(city: payload.city,
                                        conditionIDs: payload.conditionIDs,
                                        minimumTemperatures: payload.minimumTemperatures,
                                        maximumTemperatures: payload.maximumTemperatures) else {
                weatherMessage = "Weather sync is not ready. Reconnect to the watch and try again."
                return
            }
            weatherMessage = "Forecast sent to the watch."
        } catch {
            weatherMessage = error.localizedDescription
        }
    }
}

