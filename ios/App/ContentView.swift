// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import UIKit
import Photos
import UserNotifications
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var bluetooth: AsteroidBluetoothClient
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("selectedWatchName") private var selectedWatchName = ""
    @AppStorage("weatherLatitude") private var weatherLatitude = ""
    @AppStorage("weatherLongitude") private var weatherLongitude = ""
    @AppStorage("weatherUseCurrentLocation") private var weatherUseCurrentLocation = true
    @AppStorage("lastWeatherSyncTime") private var lastWeatherSyncTime = 0.0
    @StateObject private var locationProvider = WeatherLocationProvider()
    @State private var weatherAPIKey = WeatherAPIKeyStore.load()
    @State private var showingWeatherSettings = false
    @State private var screenshotAlertMessage = ""
    @State private var showingScreenshotAlert = false
    @State private var weatherAlertMessage = ""
    @State private var showingWeatherAlert = false
    @State private var weatherIsLoading = false
    @StateObject private var sshBridge = AsteroidSSHBridgeClient()
    @State private var showingSSHInstaller = false
    @State private var sshUsername = ""
    @State private var sshHost = ""
    @State private var sshPassword = ""
    @State private var selectedPackageName = ""
    @State private var selectedPackageData: Data?
    @State private var showingPackagePicker = false
    @State private var showingPackageConfirmation = false
    @State private var installerAlertMessage = ""
    @State private var showingInstallerAlert = false
    @State private var packageInstallIsRunning = false

    private var showingWatchDetails: Bool {
        if !selectedWatchName.isEmpty { return true }
        switch bluetooth.connectionState {
        case .connecting, .connected:
            return true
        case .idle, .scanning, .failed:
            return false
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if showingWatchDetails {
                    watchDetailScreen
                } else {
                    watchScanScreen
                }
            }
            .navigationTitle(showingWatchDetails ? resolvedWatchName : "AsteroidOS Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showingWatchDetails {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Unpair", role: .destructive, action: unpairWatch)
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Watch options")
                    }
                }
            }
            .onAppear {
                if selectedWatchName.isEmpty, showingWatchDetails {
                    selectedWatchName = bluetooth.activeWatchName.isEmpty ? "AsteroidOS watch" : bluetooth.activeWatchName
                } else if !showingWatchDetails {
                    bluetooth.startScanning()
                }
                Task { await syncWeatherAutomaticallyIfNeeded() }
            }
            .onChange(of: bluetooth.availability) { availability in
                if availability == .poweredOn, !showingWatchDetails {
                    bluetooth.startScanning()
                }
            }
            .onChange(of: bluetooth.connectionState) { state in
                switch state {
                case .connecting, .connected:
                    if selectedWatchName.isEmpty {
                        selectedWatchName = bluetooth.activeWatchName.isEmpty ? "AsteroidOS watch" : bluetooth.activeWatchName
                    }
                    if state == .connected {
                        Task { await syncWeatherAutomaticallyIfNeeded() }
                    }
                case .idle, .scanning, .failed:
                    break
                }
            }
            .onChange(of: bluetooth.weatherAvailable) { available in
                if available { Task { await syncWeatherAutomaticallyIfNeeded() } }
            }
            .onChange(of: bluetooth.phoneFinderAvailable) { available in
                if available { PhoneFinderNotifications.shared.enableIfNeeded() }
            }
            .onChange(of: bluetooth.phoneFinderRequestID) { requestID in
                guard requestID != nil else { return }
                PhoneFinderNotifications.shared.playAlert()
            }
            .onChange(of: weatherAPIKey) { key in
                WeatherAPIKeyStore.save(key)
                Task { await syncWeatherAutomaticallyIfNeeded() }
            }
            .onChange(of: bluetooth.screenshotData) { data in
                guard let data, let image = UIImage(data: data) else { return }
                saveScreenshotToPhotos(image)
            }
            .onChange(of: bluetooth.screenshotError) { message in
                guard let message else { return }
                screenshotAlertMessage = message
                showingScreenshotAlert = true
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    if bluetooth.isTimeSyncEnabled, bluetooth.connectionState == .connected {
                        bluetooth.synchronizeTime()
                    }
                    Task { await syncWeatherAutomaticallyIfNeeded() }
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
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
                    } catch {
                        break
                    }
                    await syncWeatherAutomaticallyIfNeeded()
                }
            }
            .sheet(isPresented: $showingWeatherSettings) {
                weatherSettingsScreen
            }
            .sheet(isPresented: $showingSSHInstaller, onDismiss: {
                sshBridge.disconnect()
            }) {
                sshInstallerScreen
            }
            .onChange(of: bluetooth.watchBridgeAvailable) { available in
                if !available { sshBridge.disconnect() }
            }
            .alert("Watch app installation", isPresented: $showingInstallerAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(installerAlertMessage)
            }
            .alert("Screenshot", isPresented: $showingScreenshotAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(screenshotAlertMessage)
            }
        }
    }

    private var resolvedWatchName: String {
        if !selectedWatchName.isEmpty { return selectedWatchName }
        if !bluetooth.activeWatchName.isEmpty { return bluetooth.activeWatchName }
        return "AsteroidOS watch"
    }

    private var watchScanScreen: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            Text(scanSummary)
                .font(.title3)
                .multilineTextAlignment(.center)
                .padding(.bottom, 22)

            ZStack {
                ScanPulse(isActive: bluetooth.connectionState == .scanning)
                Button(action: bluetooth.startScanning) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2.weight(.semibold))
                        .frame(width: 68, height: 68)
                }
                .buttonStyle(.plain)
                .modifier(LiquidGlassAction())
                .disabled(bluetooth.availability != .poweredOn)
                .accessibilityLabel("Scan for watches")
            }
            .frame(height: 126)

            Spacer(minLength: 18)

            if !bluetooth.discoveredWatches.isEmpty {
                List {
                    ForEach(bluetooth.discoveredWatches) { watch in
                        Button {
                            selectWatch(watch)
                        } label: {
                            Text(watch.name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(maxHeight: 260)
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal)
    }

    private var scanSummary: String {
        if bluetooth.availability != .poweredOn {
            return bluetooth.availability == .unknown ? "Starting Bluetooth…" : "Bluetooth unavailable"
        }
        if bluetooth.connectionState == .scanning, bluetooth.discoveredWatches.isEmpty {
            return "Searching for watches"
        }
        switch bluetooth.discoveredWatches.count {
        case 0: return "No watches found"
        case 1: return "Found one watch"
        default: return "Found \(bluetooth.discoveredWatches.count) watches"
        }
    }

    @ViewBuilder
    private var watchDetailScreen: some View {
        Group {
            if bluetooth.connectionState == .connected {
                List {
                    Section {
                        HStack {
                            Label("Connected", systemImage: "checkmark.icloud")
                            Spacer()
                            Label {
                                Text(bluetooth.batteryLevel.map { "\($0) %" } ?? "—")
                            } icon: {
                                Image(systemName: "battery.100percent")
                            }
                            .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        Button {
                            showingWeatherSettings = true
                        } label: {
                            Label("Weather settings", systemImage: "cloud.sun")
                        }
                    }

                    Section {
                        Button(action: bluetooth.requestScreenshot) {
                            Label(screenshotButtonTitle, systemImage: "photo")
                        }
                        .disabled(!bluetooth.screenshotAvailable || bluetooth.screenshotProgress != nil)
                    }

                    if bluetooth.watchFinderAvailable {
                        Section {
                            Button(action: bluetooth.findWatch) {
                                Label("Find my watch", systemImage: "applewatch.radiowaves.left.and.right")
                            }
                        }
                    }

                    Section("Watch apps") {
                        Button {
                            showingSSHInstaller = true
                        } label: {
                            Label("Install app (.ipk)", systemImage: "square.and.arrow.down")
                        }
                        Text(bluetooth.watchBridgeAvailable
                             ? "BLE bridge ready"
                             : "Connect over Wi-Fi SSH to install the bridge first.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Section {
                        Toggle(isOn: $bluetooth.isTimeSyncEnabled) {
                            Label("Synchronize time", systemImage: "clock")
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "icloud")
                        .font(.system(size: 76, weight: .regular))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(detailStatus)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                connectionButton
            }
            .padding()
        }
    }

    private var screenshotButtonTitle: String {
        bluetooth.screenshotProgress == nil ? "Grab a screenshot" : "Downloading…"
    }

    private var detailStatus: String {
        switch bluetooth.connectionState {
        case .connecting: "Connecting…"
        case .failed, .idle, .scanning: "Disconnected"
        case .connected: "Connected"
        }
    }

    private var connectionButton: some View {
        Button(action: toggleConnection) {
            Image(systemName: bluetooth.connectionState == .connected ? "bluetooth.slash" : "bluetooth")
                .font(.title2.weight(.semibold))
                .frame(width: 56, height: 56)
        }
        .buttonStyle(.plain)
        .modifier(LiquidGlassAction())
        .disabled(bluetooth.connectionState == .connecting)
        .accessibilityLabel(bluetooth.connectionState == .connected ? "Disconnect" : "Connect")
    }

    private var sshInstallerScreen: some View {
        NavigationStack {
            Form {
                Section("SSH connection") {
                    Text(sshBridge.status)
                        .foregroundStyle(.secondary)
                    TextField("SSH username", text: $sshUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("SSH password", text: $sshPassword)
                    if bluetooth.watchBridgeAvailable {
                        Button { Task { await connectSSHBridge() } } label: {
                            Label("Connect over BLE", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .disabled(sshBridge.isConnected || sshUsername.isEmpty || sshPassword.isEmpty)
                    }
                    TextField("Watch Wi-Fi address", text: $sshHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button { Task { await connectSSHOverWiFi() } } label: {
                        Label("Connect over Wi-Fi", systemImage: "wifi")
                    }
                    .disabled(sshBridge.isConnected || sshUsername.isEmpty || sshPassword.isEmpty || sshHost.isEmpty)
                    Text("For first setup, connect over Wi-Fi SSH. Compare the fingerprint with the one from trusted SSH before approving it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let fingerprint = sshBridge.observedHostKeyFingerprint {
                        Text("SSH fingerprint: \(fingerprint)")
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        Button("Trust fingerprint after checking it") {
                            do {
                                try sshBridge.approveObservedHostKey()
                            } catch {
                                installerAlertMessage = error.localizedDescription
                                showingInstallerAlert = true
                            }
                        }
                    }
                }

                Section("Package") {
                    Button {
                        showingPackagePicker = true
                    } label: {
                        Label(selectedPackageName.isEmpty ? "Choose .ipk package" : selectedPackageName,
                              systemImage: "doc")
                    }
                    Button {
                        showingPackageConfirmation = true
                    } label: {
                        if packageInstallIsRunning {
                            ProgressView("Installing package")
                        } else {
                            Label("Install on watch", systemImage: "arrow.down.to.line")
                        }
                    }
                    .disabled(selectedPackageData == nil || !sshBridge.isConnected || packageInstallIsRunning)
                }
            }
            .navigationTitle("Watch app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingSSHInstaller = false }
                }
            }
            .fileImporter(
                isPresented: $showingPackagePicker,
                allowedContentTypes: [UTType(filenameExtension: "ipk") ?? .data],
                allowsMultipleSelection: false
            ) { result in
                do {
                    guard let url = try result.get().first else { return }
                    let hasAccess = url.startAccessingSecurityScopedResource()
                    defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                    selectedPackageData = try Data(contentsOf: url)
                    selectedPackageName = url.lastPathComponent
                } catch {
                    installerAlertMessage = error.localizedDescription
                    showingInstallerAlert = true
                }
            }
            .confirmationDialog(
                "Install \(selectedPackageName) on this watch?",
                isPresented: $showingPackageConfirmation,
                titleVisibility: .visible
            ) {
                Button("Install", role: .destructive) {
                    Task { await installSelectedPackage() }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("This installs the selected package using the watch’s opkg package manager.")
            }
            .alert("Watch app installation", isPresented: $showingInstallerAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(installerAlertMessage)
            }
        }
    }

    private func connectSSHBridge() async {
        guard let identifier = bluetooth.activeWatchIdentifier else { return }
        do {
            try await sshBridge.connect(
                to: bluetooth,
                watchIdentifier: identifier,
                username: sshUsername,
                password: sshPassword
            )
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private func connectSSHOverWiFi() async {
        do {
            try await sshBridge.connectOverWiFi(host: sshHost, watchIdentifier: bluetooth.activeWatchIdentifier, username: sshUsername, password: sshPassword)
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private func installSelectedPackage() async {
        guard let data = selectedPackageData else { return }
        packageInstallIsRunning = true
        defer { packageInstallIsRunning = false }
        do {
            let output = try await sshBridge.installPackage(
                data: data,
                fileName: selectedPackageName,
                confirmed: true
            )
            installerAlertMessage = output.isEmpty ? "Package installation finished." : output
            showingInstallerAlert = true
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private var weatherSettingsScreen: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Use current location", isOn: $weatherUseCurrentLocation)
                    if !weatherUseCurrentLocation {
                        TextField("Latitude", text: $weatherLatitude)
                            .keyboardType(.numbersAndPunctuation)
                        TextField("Longitude", text: $weatherLongitude)
                            .keyboardType(.numbersAndPunctuation)
                    }
                } header: {
                    Text("Location")
                } footer: {
                    Text("Weather syncs when the watch connects and when AsteroidOS Sync returns to the foreground.")
                }

                Section {
                    SecureField("OpenWeather API key", text: $weatherAPIKey)
                } header: {
                    Text("Weather provider")
                }

                Section {
                    Button {
                        Task { await syncWeather() }
                    } label: {
                        if weatherIsLoading {
                            ProgressView("Syncing weather")
                        } else {
                            Label("Sync weather", systemImage: "cloud.sun")
                        }
                    }
                    .disabled(!bluetooth.weatherAvailable || weatherIsLoading ||
                              weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle("Weather settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingWeatherSettings = false }
                }
            }
            .alert("Weather", isPresented: $showingWeatherAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(weatherAlertMessage)
            }
        }
    }

    private func selectWatch(_ watch: WatchCandidate) {
        selectedWatchName = watch.name
        bluetooth.connect(to: watch)
    }

    private func toggleConnection() {
        if bluetooth.connectionState == .connected {
            bluetooth.disconnect()
        } else {
            bluetooth.reconnectSavedWatch()
        }
    }

    private func unpairWatch() {
        bluetooth.unpair()
        selectedWatchName = ""
        showingWeatherSettings = false
        bluetooth.startScanning()
    }

    private func saveScreenshotToPhotos(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    screenshotAlertMessage = "Allow Photos access to save the screenshot."
                    showingScreenshotAlert = true
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { saved, error in
                DispatchQueue.main.async {
                    screenshotAlertMessage = saved ? "Screenshot saved to Photos." :
                        (error?.localizedDescription ?? "Could not save the screenshot.")
                    showingScreenshotAlert = true
                }
            }
        }
    }

    @MainActor
    private func syncWeather(showErrors: Bool = true) async {
        weatherIsLoading = true
        defer { weatherIsLoading = false }
        do {
            let latitude: Double
            let longitude: Double
            if weatherUseCurrentLocation {
                let location = try await locationProvider.currentLocation()
                latitude = location.coordinate.latitude
                longitude = location.coordinate.longitude
            } else {
                guard let savedLatitude = Double(weatherLatitude.trimmingCharacters(in: .whitespacesAndNewlines)),
                      let savedLongitude = Double(weatherLongitude.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw WeatherForecastError.invalidCoordinates
                }
                latitude = savedLatitude
                longitude = savedLongitude
            }
            let payload = try await WeatherForecast.fetch(
                latitude: latitude,
                longitude: longitude,
                apiKey: weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            guard bluetooth.sendWeather(city: payload.city,
                                        conditionIDs: payload.conditionIDs,
                                        minimumTemperatures: payload.minimumTemperatures,
                                        maximumTemperatures: payload.maximumTemperatures) else {
                if showErrors {
                    weatherAlertMessage = "Weather sync is not ready. Reconnect to the watch and try again."
                    showingWeatherAlert = true
                }
                return
            }
            lastWeatherSyncTime = Date().timeIntervalSince1970
            showingWeatherSettings = false
        } catch {
            if showErrors {
                weatherAlertMessage = error.localizedDescription
                showingWeatherAlert = true
            }
        }
    }

    @MainActor
    private func syncWeatherAutomaticallyIfNeeded() async {
        guard scenePhase == .active,
              bluetooth.connectionState == .connected,
              bluetooth.weatherAvailable,
              !weatherIsLoading,
              !weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Date().timeIntervalSince1970 - lastWeatherSyncTime >= 30 * 60 else { return }
        await syncWeather()
    }
}

private final class PhoneFinderNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PhoneFinderNotifications()

    func enableIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func playAlert() {
        let content = UNMutableNotificationContent()
        content.title = "Find my phone"
        content.body = "Your AsteroidOS watch is looking for you."
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                               willPresent notification: UNNotification,
                               withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

private struct ScanPulse: View {
    let isActive: Bool
    @State private var isPulsing = false

    var body: some View {
        ZStack {
            ForEach(0..<3) { index in
                Circle()
                    .stroke(Color.accentColor.opacity(isActive && isPulsing ? 0 : 0.24), lineWidth: 1.5)
                    .frame(width: 64, height: 64)
                    .scaleEffect(isActive && isPulsing ? 1.65 : 0.8)
                    .animation(
                        isActive
                            ? .easeOut(duration: 1.8).delay(Double(index) * 0.55).repeatForever(autoreverses: false)
                            : .default,
                        value: isPulsing
                    )
            }
        }
        .frame(width: 126, height: 126)
        .onAppear { isPulsing = true }
    }
}

private struct LiquidGlassAction: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content.background(.regularMaterial, in: Circle())
        }
    }
}

