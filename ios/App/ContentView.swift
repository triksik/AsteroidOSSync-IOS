// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit
import Photos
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
    @State private var packageInstallProgress = 0.0
    @State private var weatherLastError = ""
    @State private var showingPinResetConfirmation = false

    private var showingWatchDetails: Bool {
        // Debug UI override wins over any stale selectedWatchName, so
        // scan states show the scan screen and detail states the detail
        // screen exactly as flagged. Never taken in Release.
        if bluetooth.isDebugUIOverrideActive {
            return bluetooth.debugShowsWatchDetails
        }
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
                presentDebugPageIfNeeded()
                if bluetooth.isDebugUIOverrideActive {
                    // Forced state must not be disturbed by the normal
                    // scan/reconnect/weather-sync startup paths.
                    return
                }
                if selectedWatchName.isEmpty, showingWatchDetails {
                    selectedWatchName = bluetooth.activeWatchName.isEmpty ? "AsteroidOS watch" : bluetooth.activeWatchName
                } else if !showingWatchDetails {
                    bluetooth.startScanning()
                }
                Task { await syncWeatherAutomaticallyIfNeeded() }
            }
            .onChange(of: bluetooth.availability) { availability in
                if availability == .poweredOn, !showingWatchDetails,
                   !bluetooth.isDebugUIOverrideActive {
                    bluetooth.startScanning()
                }
            }
            .onChange(of: bluetooth.connectionState) { state in
                // In debug override, fake transitions must not stamp
                // selectedWatchName or fire real weather fetches.
                guard !bluetooth.isDebugUIOverrideActive else { return }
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
                if available, !bluetooth.isDebugUIOverrideActive {
                    Task { await syncWeatherAutomaticallyIfNeeded() }
                }
            }
            .onChange(of: weatherAPIKey) { key in
                // Persist only; syncing on every keystroke fires fetches
                // with a partial key. Sync happens on submit/Done/manual.
                try? WeatherAPIKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .onChange(of: bluetooth.lastWriteError) { message in
                guard let message else { return }
                screenshotAlertMessage = message
                showingScreenshotAlert = true
            }
            .onChange(of: bluetooth.screenshotData) { data in
                guard let data else { return }
                guard let image = UIImage(data: data) else {
                    screenshotAlertMessage = "The watch sent a screenshot that could not be decoded."
                    showingScreenshotAlert = true
                    return
                }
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
                sshPassword = ""
            }) {
                sshInstallerScreen
            }
            .onChange(of: bluetooth.watchBridgeAvailable) { available in
                if !available { sshBridge.disconnect() }
            }
            .alert("AsteroidOS Sync", isPresented: $showingScreenshotAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(screenshotAlertMessage)
            }
        }
    }

    private var resolvedWatchName: String {
        if bluetooth.isDebugUIOverrideActive, !bluetooth.activeWatchName.isEmpty {
            return bluetooth.activeWatchName
        }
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
                            HStack(spacing: 12) {
                                Image(systemName: "applewatch")
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text(watch.name)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Connect to this watch")
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .frame(maxHeight: 260)
            }

            if bluetooth.discoveredWatches.isEmpty,
               bluetooth.availability == .poweredOn,
               bluetooth.connectionState != .scanning {
                Text("Make sure your watch is nearby, awake, and Bluetooth is on, then tap search again.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            Spacer(minLength: 8)

            Button {
                showingWeatherSettings = true
            } label: {
                Label("Weather settings", systemImage: "cloud.sun")
            }
            Text(betaVersionLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Beta version, experimental software")
                .padding(.top, 4)
                .padding(.bottom, 12)
        }
        .padding(.horizontal)
    }

    private var betaVersionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "3"
        return "Beta \(version) (\(build)) · Experimental"
    }

    private var scanSummary: String {
        switch bluetooth.availability {
        case .poweredOn:
            break
        case .unknown:
            return "Starting Bluetooth…"
        case .poweredOff:
            return "Bluetooth is off. Turn it on to find your watch."
        case .unauthorized:
            return "Bluetooth permission denied. Allow it in Settings > Privacy > Bluetooth."
        case .unsupported:
            return "This device does not support Bluetooth Low Energy."
        case .unavailable:
            return "Bluetooth unavailable"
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
                                Image(systemName: batterySymbol)
                            }
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(bluetooth.batteryLevel.map { "Watch battery \($0) percent" } ?? "Watch battery unknown")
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
                    Image(systemName: detailStatusSymbol)
                        .font(.system(size: 76, weight: .regular))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(detailStatus)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    if let detailStatusHint {
                        Text(detailStatusHint)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    Button {
                        showingWeatherSettings = true
                    } label: {
                        Label("Weather settings", systemImage: "cloud.sun")
                    }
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

    private var batterySymbol: String {
        switch bluetooth.batteryLevel ?? -1 {
        case 75...100: "battery.100percent"
        case 50..<75: "battery.75percent"
        case 25..<50: "battery.50percent"
        case 0..<25: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private var screenshotButtonTitle: String {
        bluetooth.screenshotProgress == nil ? "Grab a screenshot" : "Downloading…"
    }

    private var detailStatus: String {
        switch bluetooth.connectionState {
        case .connecting: "Connecting…"
        case .failed(let message): message
        case .idle, .scanning: "Disconnected"
        case .connected: "Connected"
        }
    }

    private var detailStatusSymbol: String {
        switch bluetooth.connectionState {
        case .connecting: "antenna.radiowaves.left.and.right"
        case .failed: "exclamationmark.triangle"
        case .idle, .scanning, .connected: "applewatch.slash"
        }
    }

    private var detailStatusHint: String? {
        switch bluetooth.connectionState {
        case .connecting: "Make sure your watch is nearby and awake."
        case .failed: "Tap the button below to try again."
        case .idle, .scanning: "Tap the button below to connect to your watch."
        case .connected: nil
        }
    }

    private var connectionButton: some View {
        Button(action: toggleConnection) {
            Image(systemName: bluetooth.connectionState == .connected ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right")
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
                        .disabled(sshBridge.isConnected || sshBridge.isConnecting || sshUsername.isEmpty || sshPassword.isEmpty)
                    }
                    TextField("Watch Wi-Fi address", text: $sshHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button { Task { await connectSSHOverWiFi() } } label: {
                        Label("Connect over Wi-Fi", systemImage: "wifi")
                    }
                    .disabled(sshBridge.isConnected || sshBridge.isConnecting || sshUsername.isEmpty || sshPassword.isEmpty || sshHost.isEmpty)
                    Text("For first setup, connect over Wi-Fi SSH. Compare the fingerprint with the one from trusted SSH before approving it.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if sshBridge.isConnected {
                        Button("Disconnect SSH", role: .destructive) {
                            sshBridge.disconnect()
                            sshPassword = ""
                        }
                    }
                    if let fingerprint = sshBridge.observedHostKeyFingerprint {
                        if let pinned = sshBridge.pinnedHostKeyFingerprint {
                            Text("Pinned fingerprint: \(pinned)")
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                            Text("Observed fingerprint: \(fingerprint)")
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                            Button("Replace pinned fingerprint…", role: .destructive) {
                                showingPinResetConfirmation = true
                            }
                        } else {
                            Text("SSH fingerprint: \(fingerprint)")
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                            Button("Trust fingerprint after checking it") {
                                approveHostKey()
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
                            ProgressView(value: packageInstallProgress) {
                                Text("Installing package")
                            }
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
                        .disabled(packageInstallIsRunning)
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
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0, size <= 100 * 1024 * 1024 else {
                        installerAlertMessage = "Choose a non-empty .ipk package smaller than 100 MB."
                        showingInstallerAlert = true
                        return
                    }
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
                Text("This installs \(selectedPackageName) (\((selectedPackageData?.count ?? 0) / 1024) KB) on \(resolvedWatchName) using the watch’s opkg package manager.")
            }
            .confirmationDialog(
                "Replace the pinned SSH fingerprint?",
                isPresented: $showingPinResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace fingerprint", role: .destructive) {
                    approveHostKey()
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Only do this if you verified the new fingerprint through a trusted SSH connection. A changed fingerprint can also mean another device is impersonating your watch.")
            }
            .alert("Watch app installation", isPresented: $showingInstallerAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(installerAlertMessage)
            }
        }
    }

    private func approveHostKey() {
        do {
            try sshBridge.approveObservedHostKey()
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private func connectSSHBridge() async {
        guard let identifier = bluetooth.activeWatchIdentifier else { return }
        do {
            try await sshBridge.connect(
                to: bluetooth,
                watchIdentifier: identifier,
                username: sshUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                password: sshPassword
            )
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private func connectSSHOverWiFi() async {
        do {
            try await sshBridge.connectOverWiFi(host: sshHost, watchIdentifier: bluetooth.activeWatchIdentifier, username: sshUsername.trimmingCharacters(in: .whitespacesAndNewlines), password: sshPassword)
        } catch {
            installerAlertMessage = error.localizedDescription
            showingInstallerAlert = true
        }
    }

    private func installSelectedPackage() async {
        guard let data = selectedPackageData else { return }
        packageInstallIsRunning = true
        packageInstallProgress = 0
        defer { packageInstallIsRunning = false }
        do {
            let output = try await sshBridge.installPackage(
                data: data,
                fileName: selectedPackageName,
                confirmed: true
            ) { progress in
                packageInstallProgress = progress
            }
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
                        .onChange(of: weatherUseCurrentLocation) { _ in lastWeatherSyncTime = 0 }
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
                        .onSubmit { Task { await syncWeatherAutomaticallyIfNeeded(force: true) } }
                } header: {
                    Text("Weather provider")
                } footer: {
                    Text("Create a free key at openweathermap.org. It is stored in the Keychain and sent only to OpenWeather, together with coordinates rounded to about 1 km.")
                }

                if lastWeatherSyncTime > 0 || !weatherLastError.isEmpty {
                    Section {
                        if lastWeatherSyncTime > 0 {
                            LabeledContent("Last synced",
                                           value: Date(timeIntervalSince1970: lastWeatherSyncTime)
                                               .formatted(date: .abbreviated, time: .shortened))
                        }
                        if !weatherLastError.isEmpty {
                            Text(weatherLastError)
                                .foregroundStyle(.red)
                        }
                    }
                }

                Section {
                    Button {
                        Task { await syncWeather(showErrors: true, dismissOnSuccess: true) }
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
                    Button("Done") {
                        showingWeatherSettings = false
                        Task { await syncWeatherAutomaticallyIfNeeded(force: true) }
                    }
                }
            }
            .alert("Weather", isPresented: $showingWeatherAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(weatherAlertMessage)
            }
        }
    }

    /// DEBUG-only: auto-present the sheet named by --debug-page /
    /// DEBUG_UI_PAGE / debugUIPage (weather, ssh). No-op in Release.
    private func presentDebugPageIfNeeded() {
        guard let page = DebugUIFlags.page else { return }
        // Next runloop turn so the sheet presents after first layout.
        DispatchQueue.main.async {
            switch page {
            case .weather:
                showingWeatherSettings = true
            case .ssh:
                showingSSHInstaller = true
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
        if let identifier = bluetooth.activeWatchIdentifier {
            sshBridge.deleteHostKeyPin(for: identifier)
        }
        sshBridge.disconnect()
        sshPassword = ""
        selectedPackageData = nil
        selectedPackageName = ""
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
    private func syncWeather(showErrors: Bool = true, dismissOnSuccess: Bool = false) async {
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
                guard let savedLatitude = parseCoordinate(weatherLatitude),
                      let savedLongitude = parseCoordinate(weatherLongitude) else {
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
            guard await bluetooth.sendWeather(city: payload.city,
                                              conditionIDs: payload.conditionIDs,
                                              minimumTemperatures: payload.minimumTemperatures,
                                              maximumTemperatures: payload.maximumTemperatures) else {
                weatherLastError = "Weather sync is not ready. Reconnect to the watch and try again."
                if showErrors {
                    weatherAlertMessage = weatherLastError
                    showingWeatherAlert = true
                }
                return
            }
            // Only stamp after the watch acknowledged every write.
            lastWeatherSyncTime = Date().timeIntervalSince1970
            weatherLastError = ""
            if dismissOnSuccess {
                showingWeatherSettings = false
            }
        } catch {
            weatherLastError = error.localizedDescription
            if showErrors {
                weatherAlertMessage = error.localizedDescription
                showingWeatherAlert = true
            }
        }
    }

    @MainActor
    private func syncWeatherAutomaticallyIfNeeded(force: Bool = false) async {
        // Fake availability must never trigger a real location/weather
        // fetch. Manual "Sync weather" remains available for UI testing.
        guard !bluetooth.isDebugUIOverrideActive,
              scenePhase == .active,
              bluetooth.connectionState == .connected,
              bluetooth.weatherAvailable,
              !weatherIsLoading,
              !weatherAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              force || Date().timeIntervalSince1970 - lastWeatherSyncTime >= 30 * 60 else { return }
        // Automatic syncs never pop alerts or close the settings sheet;
        // failures land in weatherLastError, shown in Weather settings.
        await syncWeather(showErrors: false)
    }

    private func parseCoordinate(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "."))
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

