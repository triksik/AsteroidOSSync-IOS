// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
// CoreBluetooth types come via CoreBluetoothMock aliases
// (CoreBluetoothTypeAliases.swift): native on device, mock in simulator.
import Foundation

public struct WatchCandidate: Identifiable, Equatable {
    public let id: UUID
    public let name: String

    fileprivate init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public enum BluetoothAvailability: Equatable {
    case unknown
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported
    case unavailable
}

public enum WatchConnectionState: Equatable {
    case idle
    case scanning
    case connecting
    case connected
    case failed(String)
}

private enum BLEWriteKind {
    case generic
    case screenshotRequest
    case bridge
}

/// Main-actor confined: all write completions fire on the main queue.
private final class WriteCompletionBox {
    private var remaining: Int
    private var allSucceeded = true
    private var finished = false
    private let completion: ((Bool) -> Void)?

    init(total: Int, completion: ((Bool) -> Void)?) {
        remaining = total
        self.completion = completion
    }

    func record(success: Bool) {
        guard !finished else { return }
        allSucceeded = allSucceeded && success
        remaining -= 1
        if remaining <= 0 {
            finished = true
            completion?(allSucceeded)
        }
    }
}

private struct PendingBLEWrite {
    let data: Data
    let characteristic: CBCharacteristic
    let failureMessage: String
    let kind: BLEWriteKind
    let completion: ((Bool) -> Void)?
}

/// A small Core Bluetooth central for the existing AsteroidOS GATT protocol.
/// UI and feature services can observe this object without depending on UIKit.
///
/// The media service (title/artist/playing/volume and media commands) is
/// deliberately not implemented: iOS gives a BLE companion app no general way
/// to read or control other apps' media sessions, so there is nothing truthful
/// to send. See ios/PORTING_REVIEW.md.
@MainActor
public final class AsteroidBluetoothClient: NSObject, ObservableObject {
    @Published public private(set) var availability: BluetoothAvailability = .unknown
    public var activeWatchIdentifier: UUID? { activePeripheral?.identifier }

    @Published public private(set) var connectionState: WatchConnectionState = .idle
    @Published public private(set) var activeWatchName = ""
    @Published public private(set) var discoveredWatches: [WatchCandidate] = []
    @Published public private(set) var batteryLevel: Int?
    @Published public private(set) var screenshotAvailable = false
    @Published public private(set) var screenshotData: Data?
    @Published public private(set) var screenshotProgress: Double?
    @Published public private(set) var screenshotError: String?
    @Published public private(set) var weatherAvailable = false
    @Published public private(set) var watchFinderAvailable = false
    @Published public private(set) var watchBridgeAvailable = false
    /// Most recent non-screenshot write failure (weather, time, find-watch).
    @Published public private(set) var lastWriteError: String?
    public let bridgeDataReceived = PassthroughSubject<Data, Never>()
    /// Fires when a bridge write fails; the SSH layer must tear down, because
    /// the byte stream now has a hole in it.
    public let bridgeWriteFailed = PassthroughSubject<Void, Never>()
    @Published public private(set) var phoneFinderAvailable = false
    @Published public private(set) var phoneFinderRequestID: UUID?
    @Published public var isTimeSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isTimeSyncEnabled, forKey: Self.timeSyncPreferenceKey)
            if isTimeSyncEnabled, connectionState == .connected {
                synchronizeTime()
            }
        }
    }

    private static let timeSyncPreferenceKey = "timeSyncEnabled"
    private static let savedWatchIdentifierKey = "savedWatchIdentifier"
    /// The watch drops GATT values over 512 bytes; Android caps chunks the same way.
    private static let maximumAttributeLength = 512
    private static let maximumQueuedWriteBytes = 4 * 1024 * 1024

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var shouldReconnect = true
    private var userDisconnected = false
    private var timeCharacteristic: CBCharacteristic?
    private var screenshotRequestCharacteristic: CBCharacteristic?
    private var screenshotContentCharacteristic: CBCharacteristic?
    private var notificationUpdateCharacteristic: CBCharacteristic?
    private var notificationFeedbackCharacteristic: CBCharacteristic?
    private var bridgeCharacteristics: [CBUUID: CBCharacteristic] = [:]
    private var weatherCharacteristics: [CBUUID: CBCharacteristic] = [:]
    private var screenshotIsDownloading = false
    private var screenshotExpectedSize: Int?
    private var screenshotBuffer = Data()
    private var screenshotTimeout: DispatchWorkItem?
    private var scanTimeout: DispatchWorkItem?
    private var reconnectWorkItem: DispatchWorkItem?
    private var writeQueue: [PendingBLEWrite] = []
    private var queuedWriteBytes = 0
    private var writeInFlight = false
    private var activeWrite: PendingBLEWrite?
    private var bridgeResetContinuation: CheckedContinuation<Void, Never>?

    /// DEBUG-only fake UI state (see DebugUIState.swift). Always nil in
    /// Release because DebugUIFlags.state is compiled out there. When set,
    /// no CBCentralManager is created and every action below is simulated,
    /// so the simulator can show every page as in regular use.
    public let debugUIState: DebugUIState?
    public var isDebugUIOverrideActive: Bool { debugUIState != nil }
    /// Whether the debug override currently shows the watch-detail screen.
    /// Derived from live (fake) state so toggles move between screens the
    /// way regular use does, and a stale selectedWatchName cannot win.
    public var debugShowsWatchDetails: Bool {
        switch connectionState {
        case .connecting, .connected, .failed:
            return true
        case .idle, .scanning:
            return availability == .poweredOn && !activeWatchName.isEmpty
        }
    }
    private var debugTransition: DispatchWorkItem?

    /// `forceMockBluetooth` is for tests: it makes CoreBluetoothMock use
    /// its simulated stack even on a macOS test host (not a simulator),
    /// where the factory would otherwise return the native manager.
    public init(forceMockBluetooth: Bool = false) {
        isTimeSyncEnabled = UserDefaults.standard.object(forKey: Self.timeSyncPreferenceKey) as? Bool ?? true
        debugUIState = DebugUIFlags.state
        super.init()
        if let debugUIState {
            // No central manager at all: the simulator would only report
            // .unsupported and overwrite the forced state, and creating one
            // can also trigger a Bluetooth permission prompt.
            applyDebugUIState(debugUIState)
        } else {
            central = CBCentralManagerFactory.instance(
                delegate: self,
                queue: .main,
                options: [CBCentralManagerOptionRestoreIdentifierKey: "org.asteroidos.sync.ios.central"],
                forceMock: forceMockBluetooth
            )
        }
    }

    // MARK: - Debug UI override (DEBUG builds only; see DebugUIState.swift)

    private static let debugWatchName = "AsteroidOS watch"
    private static var debugDiscoveredWatches: [WatchCandidate] {
        // Fixed UUIDs so the fake list is stable across relaunches.
        [
            WatchCandidate(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                           name: "AsteroidOS watch"),
            WatchCandidate(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
                           name: "AsteroidOS watch 2"),
            WatchCandidate(id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!,
                           name: "AsteroidOS watch 3")
        ]
    }

    /// Applies a fake state exactly as the UI would see it in regular use.
    /// The initial `connecting` state completes after a delay long enough
    /// for CI screenshots to capture it first; user-initiated connections
    /// use a shorter delay (see scheduleDebugConnection).
    private func applyDebugUIState(_ state: DebugUIState, watchName: String = debugWatchName) {
        debugTransition?.cancel()
        debugTransition = nil
        lastWriteError = nil
        screenshotError = nil
        screenshotProgress = nil
        screenshotData = nil
        screenshotIsDownloading = false
        // phoneFinderAvailable stays false: it would make the app request
        // notification permission, which is not part of the UI under test.
        phoneFinderAvailable = false
        switch state {
        case .scanEmpty:
            availability = .poweredOn
            connectionState = .scanning
            activeWatchName = ""
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .scanFound:
            availability = .poweredOn
            connectionState = .scanning
            activeWatchName = ""
            discoveredWatches = Self.debugDiscoveredWatches
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .connecting:
            availability = .poweredOn
            connectionState = .connecting
            activeWatchName = watchName
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
            scheduleDebugConnection(watchName: watchName, delay: 8)
        case .connected:
            availability = .poweredOn
            connectionState = .connected
            activeWatchName = watchName
            discoveredWatches = []
            batteryLevel = 73
            setDebugFeaturesAvailable(true)
        case .disconnected:
            availability = .poweredOn
            connectionState = .idle
            activeWatchName = watchName
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .bluetoothOff:
            availability = .poweredOff
            connectionState = .idle
            activeWatchName = ""
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .unauthorized:
            availability = .unauthorized
            connectionState = .idle
            activeWatchName = ""
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .unsupported:
            availability = .unsupported
            connectionState = .idle
            activeWatchName = ""
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        case .failed:
            availability = .poweredOn
            connectionState = .failed("Could not connect to the watch.")
            activeWatchName = watchName
            discoveredWatches = []
            batteryLevel = nil
            setDebugFeaturesAvailable(false)
        }
    }

    private func setDebugFeaturesAvailable(_ available: Bool) {
        screenshotAvailable = available
        weatherAvailable = available
        watchFinderAvailable = available
        watchBridgeAvailable = available
    }

    private func scheduleDebugConnection(watchName: String, delay: TimeInterval) {
        debugTransition?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isDebugUIOverrideActive,
                  self.connectionState == .connecting else { return }
            self.applyDebugUIState(.connected, watchName: watchName)
        }
        debugTransition = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Scanning and connection

    public func startScanning() {
        if isDebugUIOverrideActive {
            // Fake scan: clear, search, then "find" the fake watches.
            // (The initial scan-empty state stays empty until the user
            // taps scan, so screenshots can capture the empty state.)
            guard availability == .poweredOn,
                  connectionState != .connected, connectionState != .connecting else { return }
            debugTransition?.cancel()
            discoveredWatches = []
            connectionState = .scanning
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isDebugUIOverrideActive,
                      self.connectionState == .scanning else { return }
                self.discoveredWatches = Self.debugDiscoveredWatches
            }
            debugTransition = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
            return
        }
        guard availability == .poweredOn else { return }
        // Scanning must not overwrite the state of a live/pending connection.
        guard connectionState != .connected, connectionState != .connecting else { return }
        discoveredWatches = []
        peripherals.removeAll()
        connectionState = .scanning
        scanTimeout?.cancel()
        central.scanForPeripherals(
            withServices: [CBUUID(string: AsteroidProtocol.advertisedService)],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connectionState == .scanning else { return }
            self.central.stopScan()
            self.connectionState = .idle
        }
        scanTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
    }

    public func stopScanning() {
        if isDebugUIOverrideActive {
            debugTransition?.cancel()
            debugTransition = nil
            if connectionState == .scanning {
                connectionState = .idle
            }
            return
        }
        scanTimeout?.cancel()
        scanTimeout = nil
        central.stopScan()
        if connectionState == .scanning {
            connectionState = .idle
        }
    }

    public func connect(to candidate: WatchCandidate) {
        if isDebugUIOverrideActive {
            guard availability == .poweredOn else { return }
            applyDebugUIState(.connecting, watchName: candidate.name)
            scheduleDebugConnection(watchName: candidate.name, delay: 1.2)
            return
        }
        guard availability == .poweredOn, let peripheral = peripherals[candidate.id] else { return }
        beginConnection(to: peripheral, name: candidate.name)
    }

    public func disconnect() {
        if isDebugUIOverrideActive {
            applyDebugUIState(.disconnected,
                              watchName: activeWatchName.isEmpty ? Self.debugWatchName : activeWatchName)
            return
        }
        shouldReconnect = false
        userDisconnected = true
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        connectionState = .idle
        if let activePeripheral {
            central.cancelPeripheralConnection(activePeripheral)
        }
        resetConnectionState()
    }

    /// Reconnect to the previously selected watch without returning to discovery.
    /// Falls back to scanning when iOS no longer knows the peripheral.
    public func reconnectSavedWatch() {
        if isDebugUIOverrideActive {
            guard availability == .poweredOn else { return }
            let name = activeWatchName.isEmpty ? Self.debugWatchName : activeWatchName
            applyDebugUIState(.connecting, watchName: name)
            scheduleDebugConnection(watchName: name, delay: 1.2)
            return
        }
        guard availability == .poweredOn else { return }
        guard let identifierString = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey),
              let identifier = UUID(uuidString: identifierString) else {
            connectionState = .failed("No watch has been paired yet. Scan to choose one.")
            return
        }
        guard let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
            // iOS forgot this peripheral (e.g. Bluetooth was reset); rediscover it.
            connectionState = .idle
            startScanning()
            return
        }
        beginConnection(to: peripheral, name: peripheral.name ?? activeWatchName)
    }

    /// Forget the selected watch and disconnect it if it is currently connected.
    public func unpair() {
        if isDebugUIOverrideActive {
            // Back to the scan screen; ContentView then calls
            // startScanning(), which fakes finding watches again.
            applyDebugUIState(.scanEmpty)
            return
        }
        UserDefaults.standard.removeObject(forKey: Self.savedWatchIdentifierKey)
        shouldReconnect = false
        userDisconnected = true
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        if let activePeripheral {
            central.cancelPeripheralConnection(activePeripheral)
        }
        activePeripheral = nil
        activeWatchName = ""
        connectionState = .idle
        screenshotData = nil
        resetConnectionState()
    }

    private func beginConnection(to peripheral: CBPeripheral, name: String) {
        scanTimeout?.cancel()
        scanTimeout = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        central.stopScan()
        if let previous = activePeripheral, previous.identifier != peripheral.identifier {
            // Never keep two watches live with this object as delegate.
            central.cancelPeripheralConnection(previous)
        }
        resetConnectionState()
        connectionState = .connecting
        activePeripheral = peripheral
        if !name.isEmpty {
            activeWatchName = name
        }
        shouldReconnect = true
        userDisconnected = false
        peripheral.delegate = self
        if peripheral.state == .connected {
            connectionState = .connected
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.savedWatchIdentifierKey)
            discoverWatchServices(on: peripheral)
        } else {
            central.connect(peripheral)
        }
    }

    /// Clears every per-connection characteristic, flag, queued write and
    /// in-flight marker. Used on disconnect, unpair, power-off and failure so
    /// stale state can never flush to the next watch or deadlock the queue.
    private func resetConnectionState() {
        let pending = writeQueue + (activeWrite.map { [$0] } ?? [])
        writeQueue.removeAll()
        queuedWriteBytes = 0
        writeInFlight = false
        activeWrite = nil
        for write in pending {
            write.completion?(false)
        }
        timeCharacteristic = nil
        screenshotRequestCharacteristic = nil
        screenshotContentCharacteristic = nil
        notificationUpdateCharacteristic = nil
        notificationFeedbackCharacteristic = nil
        bridgeCharacteristics.removeAll()
        weatherCharacteristics.removeAll()
        batteryLevel = nil
        screenshotAvailable = false
        weatherAvailable = false
        watchFinderAvailable = false
        watchBridgeAvailable = false
        phoneFinderAvailable = false
        screenshotIsDownloading = false
        screenshotExpectedSize = nil
        screenshotBuffer.removeAll(keepingCapacity: false)
        screenshotTimeout?.cancel()
        screenshotTimeout = nil
        screenshotProgress = nil
        bridgeResetContinuation?.resume()
        bridgeResetContinuation = nil
    }

    // MARK: - Features

    /// Ask the watch to show AsteroidOS Sync's stock "find my watch" alert.
    /// This is a notification on the watch, not location tracking.
    public func findWatch() {
        if isDebugUIOverrideActive {
            lastWriteError = connectionState == .connected
                ? nil
                : "Connect to the watch before using the watch finder."
            return
        }
        guard activePeripheral?.state == .connected,
              let characteristic = notificationUpdateCharacteristic else {
            lastWriteError = "Connect to the watch before using the watch finder."
            return
        }
        lastWriteError = nil
        let remove = AsteroidProtocol.Notification.removedPayload()
        let notification = AsteroidProtocol.Notification.findWatchPayload()
        enqueueWrite(Data(remove.utf8), to: characteristic,
                     failureMessage: "Could not send the watch finder alert.")
        enqueueWrite(Data(notification.utf8), to: characteristic,
                     failureMessage: "Could not send the watch finder alert.")
    }

    /// Ask the watch to send its current screenshot using the existing GATT protocol.
    public func requestScreenshot() {
        if isDebugUIOverrideActive {
            // Simulate transfer progress, then finish without data:
            // fabricating an image would trigger the Photos save flow.
            guard connectionState == .connected, !screenshotIsDownloading else { return }
            screenshotError = nil
            screenshotIsDownloading = true
            screenshotProgress = 0
            for step in 1...4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.4) { [weak self] in
                    guard let self, self.isDebugUIOverrideActive, self.screenshotIsDownloading else { return }
                    if step < 4 {
                        self.screenshotProgress = Double(step) / 4
                    } else {
                        self.screenshotIsDownloading = false
                        self.screenshotProgress = nil
                    }
                }
            }
            return
        }
        guard !screenshotIsDownloading,
              activePeripheral?.state == .connected,
              let characteristic = screenshotRequestCharacteristic,
              screenshotContentCharacteristic != nil else { return }
        screenshotData = nil
        screenshotError = nil
        screenshotExpectedSize = nil
        screenshotBuffer.removeAll(keepingCapacity: true)
        screenshotIsDownloading = true
        screenshotProgress = 0
        screenshotTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.screenshotIsDownloading else { return }
            self.failScreenshot("The watch did not finish sending the screenshot. Try again.")
        }
        screenshotTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
        enqueueWrite(Data([0]), to: characteristic,
                     failureMessage: "The watch screenshot request could not be sent.",
                     kind: .screenshotRequest)
    }

    /// Send opaque SSH stream bytes through the optional watch bridge.
    /// Callers must use a real SSH implementation; this method only transports bytes.
    public func sendBridgeData(_ data: Data) -> Bool {
        // No fake SSH peer exists; reporting failure makes the SSH layer
        // error out immediately instead of hanging on a swallowed stream.
        if isDebugUIOverrideActive { return false }
        guard activePeripheral?.state == .connected,
              let characteristic = bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch)],
              characteristic.properties.contains(.write) else { return false }
        return enqueueWrite(data, to: characteristic,
                            failureMessage: "Could not send data to the watch bridge.",
                            kind: .bridge)
    }

    /// Toggle the bridge indication subscription off and back on. The watch
    /// resets its SSH socket when the subscription ends, so this gives every
    /// BLE SSH attempt a clean session instead of injecting a new handshake
    /// into the previous one.
    public func resetBridgeSubscription() async {
        guard let peripheral = activePeripheral, peripheral.state == .connected,
              let characteristic = bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)],
              characteristic.isNotifying else { return }
        peripheral.setNotifyValue(false, for: characteristic)
        await withCheckedContinuation { continuation in
            bridgeResetContinuation = continuation
            // Never hang the caller if the callback is lost.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.bridgeResetContinuation != nil else { return }
                self.bridgeResetContinuation?.resume()
                self.bridgeResetContinuation = nil
            }
        }
        guard activePeripheral?.identifier == peripheral.identifier,
              peripheral.state == .connected else { return }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    /// Push the current local clock value using the wire format used by Android.
    public func synchronizeTime(date: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        if isDebugUIOverrideActive { return }
        guard activePeripheral?.state == .connected, let characteristic = timeCharacteristic else { return }
        guard characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else {
            lastWriteError = "The watch time characteristic is not writable."
            return
        }
        enqueueWrite(AsteroidProtocol.Time.payload(for: date, calendar: calendar),
                     to: characteristic,
                     failureMessage: "Could not sync time with the watch.")
    }

    /// Send the existing city and five-day forecast payloads to the watch.
    /// Returns true only after every write has actually been acknowledged
    /// (or handed to the radio for write-without-response characteristics).
    public func sendWeather(city: Data, conditionIDs: Data, minimumTemperatures: Data, maximumTemperatures: Data) async -> Bool {
        if isDebugUIOverrideActive {
            // Simulated watch acknowledgement; automatic sync is guarded
            // off in ContentView, so this only answers manual syncs.
            return connectionState == .connected
        }
        let payloads: [(String, Data)] = [
            (AsteroidProtocol.Weather.city, city),
            (AsteroidProtocol.Weather.conditionIDs, conditionIDs),
            (AsteroidProtocol.Weather.maximumTemperatures, maximumTemperatures),
            (AsteroidProtocol.Weather.minimumTemperatures, minimumTemperatures)
        ]
        guard activePeripheral?.state == .connected,
              !city.isEmpty,
              conditionIDs.count == 10, minimumTemperatures.count == 10, maximumTemperatures.count == 10,
              payloads.allSatisfy({ weatherCharacteristics[CBUUID(string: $0.0)] != nil }) else { return false }
        lastWriteError = nil
        for (uuid, data) in payloads {
            guard let characteristic = weatherCharacteristics[CBUUID(string: uuid)] else { return false }
            let accepted = await withCheckedContinuation { continuation in
                let enqueued = enqueueWrite(data, to: characteristic,
                                            failureMessage: "Could not send weather to the watch.") { success in
                    continuation.resume(returning: success)
                }
                if !enqueued {
                    continuation.resume(returning: false)
                }
            }
            if !accepted { return false }
        }
        return true
    }

    // MARK: - Write queue

    private func discoverWatchServices(on peripheral: CBPeripheral) {
        peripheral.discoverServices([
            CBUUID(string: AsteroidProtocol.Battery.service),
            CBUUID(string: AsteroidProtocol.Time.service),
            CBUUID(string: AsteroidProtocol.Screenshot.service),
            CBUUID(string: AsteroidProtocol.Weather.service),
            CBUUID(string: AsteroidProtocol.Notification.service),
            CBUUID(string: AsteroidProtocol.Bridge.service)
        ])
    }

    /// Enqueues a value, chunked the way Android's splitter does
    /// (min(MTU - 3, 512)); the watch reassembles consecutive chunks.
    /// Returns false when the value cannot be queued at all.
    @discardableResult
    private func enqueueWrite(_ data: Data, to characteristic: CBCharacteristic,
                              failureMessage: String, kind: BLEWriteKind = .generic,
                              completion: ((Bool) -> Void)? = nil) -> Bool {
        guard let peripheral = activePeripheral, peripheral.state == .connected else {
            reportWriteFailure(failureMessage, kind: kind)
            return false
        }
        let usesWriteWithResponse = characteristic.properties.contains(.write)
        guard usesWriteWithResponse || characteristic.properties.contains(.writeWithoutResponse) else {
            reportWriteFailure(failureMessage, kind: kind)
            return false
        }
        guard queuedWriteBytes + data.count <= Self.maximumQueuedWriteBytes else {
            reportWriteFailure(failureMessage, kind: kind)
            if kind == .bridge { bridgeWriteFailed.send() }
            return false
        }
        let limit = peripheral.maximumWriteValueLength(for: usesWriteWithResponse ? .withResponse : .withoutResponse)
        let chunkSize = max(1, min(limit, Self.maximumAttributeLength))
        let chunks = stride(from: 0, to: max(data.count, 1), by: chunkSize).map { start -> Data in
            data.subdata(in: start..<min(start + chunkSize, data.count))
        }
        // Aggregate chunk completions: caller hears success only if every
        // chunk succeeded, exactly once even if the queue is flushed.
        let box = WriteCompletionBox(total: chunks.count, completion: completion)
        for chunk in chunks {
            writeQueue.append(PendingBLEWrite(data: chunk, characteristic: characteristic,
                                              failureMessage: failureMessage, kind: kind,
                                              completion: { box.record(success: $0) }))
            queuedWriteBytes += chunk.count
        }
        pumpWriteQueue()
        return true
    }

    private func reportWriteFailure(_ message: String, kind: BLEWriteKind) {
        switch kind {
        case .screenshotRequest:
            failScreenshot(message)
        case .bridge:
            lastWriteError = message
        case .generic:
            lastWriteError = message
        }
    }

    private func pumpWriteQueue() {
        guard let peripheral = activePeripheral, peripheral.state == .connected else { return }
        while let next = writeQueue.first {
            if next.characteristic.properties.contains(.write) {
                guard !writeInFlight else { return }
                writeQueue.removeFirst()
                queuedWriteBytes -= next.data.count
                writeInFlight = true
                activeWrite = next
                peripheral.writeValue(next.data, for: next.characteristic, type: .withResponse)
                return
            }
            guard peripheral.canSendWriteWithoutResponse else { return }
            writeQueue.removeFirst()
            queuedWriteBytes -= next.data.count
            peripheral.writeValue(next.data, for: next.characteristic, type: .withoutResponse)
            next.completion?(true)
        }
    }

    private func failScreenshot(_ message: String) {
        screenshotTimeout?.cancel()
        screenshotTimeout = nil
        screenshotIsDownloading = false
        screenshotExpectedSize = nil
        screenshotBuffer.removeAll(keepingCapacity: false)
        screenshotProgress = nil
        screenshotError = message
    }

    private func receiveScreenshotChunk(_ data: Data) {
        // Ignore unsolicited/late notifications when no download is running.
        guard screenshotIsDownloading else { return }
        if screenshotExpectedSize == nil {
            guard let size = AsteroidProtocol.Screenshot.headerSize(from: data) else {
                failScreenshot("The watch sent an invalid screenshot header.")
                return
            }
            guard size > 0, size <= 32 * 1024 * 1024 else {
                failScreenshot("The watch reported an invalid screenshot size.")
                return
            }
            screenshotExpectedSize = size
            screenshotBuffer.reserveCapacity(size)
            screenshotProgress = 0
            return
        }

        guard let expectedSize = screenshotExpectedSize,
              screenshotBuffer.count + data.count <= expectedSize else {
            failScreenshot("The screenshot data was longer than the watch reported.")
            return
        }

        screenshotBuffer.append(data)
        screenshotProgress = Double(screenshotBuffer.count) / Double(expectedSize)
        if screenshotBuffer.count == expectedSize {
            screenshotTimeout?.cancel()
            screenshotTimeout = nil
            screenshotIsDownloading = false
            screenshotData = screenshotBuffer
            screenshotExpectedSize = nil
            screenshotBuffer.removeAll(keepingCapacity: false)
            screenshotProgress = nil
        }
    }

    private func refreshFeatureAvailability() {
        screenshotAvailable = screenshotRequestCharacteristic != nil
            && screenshotContentCharacteristic?.isNotifying == true
        weatherAvailable = weatherCharacteristics.count == 4
            && weatherCharacteristics.values.allSatisfy {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }
        let bridgeIDs = [
            CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch),
            CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)
        ]
        watchBridgeAvailable = bridgeIDs.allSatisfy { bridgeCharacteristics[$0] != nil }
            && bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch)]?.properties.contains(.write) == true
            && bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)]?.isNotifying == true
        phoneFinderAvailable = notificationFeedbackCharacteristic?.isNotifying == true
    }

    private func isActive(_ peripheral: CBPeripheral) -> Bool {
        peripheral.identifier == activePeripheral?.identifier
    }
}

extension AsteroidBluetoothClient: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // Never let real Bluetooth state (e.g. simulator .unsupported)
        // overwrite a forced debug UI state.
        guard !isDebugUIOverrideActive else { return }
        switch central.state {
        case .poweredOn:
            availability = .poweredOn
            restoreLastWatchIfAvailable()
        case .poweredOff:
            availability = .poweredOff
            connectionState = .idle
            activePeripheral = nil
            resetConnectionState()
        case .unauthorized:
            availability = .unauthorized
            connectionState = .idle
            activePeripheral = nil
            resetConnectionState()
        case .unsupported:
            availability = .unsupported
            connectionState = .idle
            activePeripheral = nil
            resetConnectionState()
        default:
            availability = .unavailable
        }
    }

    private func restoreLastWatchIfAvailable() {
        guard activePeripheral == nil, !userDisconnected,
              let identifierString = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey),
              let identifier = UUID(uuidString: identifierString),
              let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else { return }
        beginConnection(to: peripheral, name: peripheral.name ?? "AsteroidOS watch")
    }

    public func centralManager(_ central: CBCentralManager,
                               willRestoreState dict: [String: Any]) {
        guard !isDebugUIOverrideActive else { return }
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let savedIdentifier = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey)
        for peripheral in restored {
            guard peripheral.identifier.uuidString == savedIdentifier, !userDisconnected else {
                // Not the paired watch (or user disconnected): don't adopt it.
                central.cancelPeripheralConnection(peripheral)
                continue
            }
            beginConnection(to: peripheral, name: peripheral.name ?? "AsteroidOS watch")
        }
        if activePeripheral == nil,
           let scanServices = dict[CBCentralManagerRestoredStateScanServicesKey] as? [CBUUID],
           !scanServices.isEmpty {
            // A scan was running when the app was terminated; resume it once
            // Bluetooth reports poweredOn (startScanning guards on that).
            connectionState = .idle
            startScanning()
        }
    }

    public func centralManager(_ central: CBCentralManager,
                               didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any],
                               rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (advertisedName ?? peripheral.name)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = WatchCandidate(id: peripheral.identifier,
                                       name: (name?.isEmpty == false ? name : nil) ?? "AsteroidOS watch")
        if let index = discoveredWatches.firstIndex(where: { $0.id == candidate.id }) {
            discoveredWatches[index] = candidate
        } else {
            discoveredWatches.append(candidate)
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isActive(peripheral) else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        scanTimeout?.cancel()
        scanTimeout = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        if let name = peripheral.name, !name.isEmpty {
            activeWatchName = name
        }
        // Only a successful connection earns the saved-watch slot.
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.savedWatchIdentifierKey)
        peripheral.delegate = self
        connectionState = .connected
        resetConnectionState()
        discoverWatchServices(on: peripheral)
    }

    public func centralManager(_ central: CBCentralManager,
                               didFailToConnect peripheral: CBPeripheral,
                               error: Error?) {
        guard isActive(peripheral) else { return }
        resetConnectionState()
        let savedIdentifier = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey)
        if shouldReconnect, !userDisconnected,
           savedIdentifier == peripheral.identifier.uuidString,
           availability == .poweredOn {
            // Retry the saved watch after a short delay instead of giving up.
            connectionState = .connecting
            let retry = DispatchWorkItem { [weak self] in
                guard let self, self.isActive(peripheral), self.availability == .poweredOn,
                      !self.userDisconnected else { return }
                self.central.connect(peripheral)
            }
            reconnectWorkItem = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: retry)
        } else {
            activePeripheral = nil
            connectionState = .failed(error?.localizedDescription ?? "Could not connect to the watch.")
        }
    }

    public func centralManager(_ central: CBCentralManager,
                               didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        guard isActive(peripheral) else { return }
        resetConnectionState()
        let savedIdentifier = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey)
        if shouldReconnect, !userDisconnected,
           savedIdentifier == peripheral.identifier.uuidString,
           availability == .poweredOn {
            connectionState = .connecting
            activePeripheral = peripheral
            central.connect(peripheral)
        } else {
            activePeripheral = nil
            if userDisconnected || !shouldReconnect {
                connectionState = .idle
            } else {
                connectionState = error.map { .failed($0.localizedDescription) } ?? .idle
            }
        }
    }
}

extension AsteroidBluetoothClient: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isActive(peripheral) else { return }
        guard error == nil, let services = peripheral.services else {
            lastWriteError = error?.localizedDescription ?? "Could not read watch services."
            return
        }
        if services.isEmpty {
            lastWriteError = "The connected device does not expose AsteroidOS services."
        }

        for service in services {
            let characteristicUUIDs: [CBUUID]
            if service.uuid == CBUUID(string: AsteroidProtocol.Battery.service) {
                characteristicUUIDs = [CBUUID(string: AsteroidProtocol.Battery.level)]
            } else if service.uuid == CBUUID(string: AsteroidProtocol.Time.service) {
                characteristicUUIDs = [CBUUID(string: AsteroidProtocol.Time.set)]
            } else if service.uuid == CBUUID(string: AsteroidProtocol.Screenshot.service) {
                characteristicUUIDs = [
                    CBUUID(string: AsteroidProtocol.Screenshot.request),
                    CBUUID(string: AsteroidProtocol.Screenshot.content)
                ]
            } else if service.uuid == CBUUID(string: AsteroidProtocol.Weather.service) {
                characteristicUUIDs = [
                    CBUUID(string: AsteroidProtocol.Weather.city),
                    CBUUID(string: AsteroidProtocol.Weather.conditionIDs),
                    CBUUID(string: AsteroidProtocol.Weather.minimumTemperatures),
                    CBUUID(string: AsteroidProtocol.Weather.maximumTemperatures)
                ]
            } else if service.uuid == CBUUID(string: AsteroidProtocol.Notification.service) {
                characteristicUUIDs = [
                    CBUUID(string: AsteroidProtocol.Notification.update),
                    CBUUID(string: AsteroidProtocol.Notification.feedback)
                ]
            } else if service.uuid == CBUUID(string: AsteroidProtocol.Bridge.service) {
                characteristicUUIDs = [
                    CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch),
                    CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)
                ]
            } else {
                continue
            }
            peripheral.discoverCharacteristics(characteristicUUIDs, for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard isActive(peripheral), peripheral.state == .connected else { return }
        // GATT changed under us (e.g. bridge package just installed): rediscover.
        resetConnectionState()
        discoverWatchServices(on: peripheral)
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didDiscoverCharacteristicsFor service: CBService,
                           error: Error?) {
        guard isActive(peripheral) else { return }
        guard error == nil, let characteristics = service.characteristics else {
            lastWriteError = error?.localizedDescription ?? "Could not read watch characteristics."
            return
        }
        for characteristic in characteristics {
            switch characteristic.uuid.uuidString.uppercased() {
            case AsteroidProtocol.Battery.level:
                if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
                if characteristic.properties.contains(.read) {
                    peripheral.readValue(for: characteristic)
                }
                if let value = characteristic.value?.first {
                    batteryLevel = min(100, Int(value))
                }
            case AsteroidProtocol.Time.set:
                timeCharacteristic = characteristic
                if isTimeSyncEnabled {
                    synchronizeTime()
                }
            case AsteroidProtocol.Screenshot.request:
                screenshotRequestCharacteristic = characteristic
            case AsteroidProtocol.Screenshot.content:
                screenshotContentCharacteristic = characteristic
                if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            case AsteroidProtocol.Notification.update:
                guard characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else { continue }
                notificationUpdateCharacteristic = characteristic
                watchFinderAvailable = true
            case AsteroidProtocol.Notification.feedback:
                guard characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) else { continue }
                notificationFeedbackCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            case AsteroidProtocol.Bridge.phoneToWatch, AsteroidProtocol.Bridge.watchToPhone:
                bridgeCharacteristics[characteristic.uuid] = characteristic
                if characteristic.uuid == CBUUID(string: AsteroidProtocol.Bridge.watchToPhone),
                   characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            case AsteroidProtocol.Weather.city, AsteroidProtocol.Weather.conditionIDs,
                 AsteroidProtocol.Weather.minimumTemperatures, AsteroidProtocol.Weather.maximumTemperatures:
                weatherCharacteristics[characteristic.uuid] = characteristic
            default:
                continue
            }
        }
        refreshFeatureAvailability()
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard isActive(peripheral) else { return }
        if characteristic.uuid == CBUUID(string: AsteroidProtocol.Bridge.watchToPhone),
           !characteristic.isNotifying, bridgeResetContinuation != nil {
            // The unsubscribe half of resetBridgeSubscription() landed.
            bridgeResetContinuation?.resume()
            bridgeResetContinuation = nil
        }
        if error != nil {
            lastWriteError = "The watch rejected a notification subscription."
        }
        refreshFeatureAvailability()
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard isActive(peripheral) else { return }
        if let error {
            if characteristic.uuid == CBUUID(string: AsteroidProtocol.Screenshot.content),
               screenshotIsDownloading {
                failScreenshot("The screenshot transfer failed: \(error.localizedDescription)")
            }
            return
        }
        guard let value = characteristic.value else { return }
        switch characteristic.uuid.uuidString.uppercased() {
        case AsteroidProtocol.Battery.level:
            if let level = value.first {
                batteryLevel = min(100, Int(level))
            }
        case AsteroidProtocol.Screenshot.content:
            receiveScreenshotChunk(value)
        case AsteroidProtocol.Notification.feedback:
            if value.first == AsteroidProtocol.BridgeEvent.findPhone {
                phoneFinderRequestID = UUID()
            }
        case AsteroidProtocol.Bridge.watchToPhone:
            bridgeDataReceived.send(value)
        default:
            break
        }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didWriteValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard isActive(peripheral) else { return }
        let finished = activeWrite
        writeInFlight = false
        activeWrite = nil
        if error != nil, let failed = finished {
            reportWriteFailure(failed.failureMessage, kind: failed.kind)
            if failed.kind == .bridge {
                // The SSH byte stream has a hole; drop the rest and tell the
                // SSH layer to disconnect instead of corrupting the session.
                let pending = writeQueue
                writeQueue.removeAll()
                queuedWriteBytes = 0
                for write in pending { write.completion?(false) }
                bridgeWriteFailed.send()
            }
            finished?.completion?(false)
        } else {
            finished?.completion?(true)
        }
        pumpWriteQueue()
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard isActive(peripheral) else { return }
        pumpWriteQueue()
    }
}
