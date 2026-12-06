// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import CoreBluetooth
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
    case unavailable
}

public enum WatchConnectionState: Equatable {
    case idle
    case scanning
    case connecting
    case connected
    case failed(String)
}

private struct PendingBLEWrite {
    let data: Data
    let characteristic: CBCharacteristic
    let failureMessage: String
}

/// A small Core Bluetooth central for the existing AsteroidOS GATT protocol.
/// UI and feature services can observe this object without depending on UIKit.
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
    public let bridgeDataReceived = PassthroughSubject<Data, Never>()
    @Published public private(set) var phoneFinderAvailable = false
    @Published public private(set) var phoneFinderRequestID: UUID?
    @Published public var isTimeSyncEnabled: Bool {
        didSet { UserDefaults.standard.set(isTimeSyncEnabled, forKey: Self.timeSyncPreferenceKey) }
    }

    private static let timeSyncPreferenceKey = "timeSyncEnabled"
    private static let savedWatchIdentifierKey = "savedWatchIdentifier"
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var shouldReconnect = true
    private var timeCharacteristic: CBCharacteristic?
    private var screenshotRequestCharacteristic: CBCharacteristic?
    private var notificationUpdateCharacteristic: CBCharacteristic?
    private var bridgeCharacteristics: [CBUUID: CBCharacteristic] = [:]
    private var weatherCharacteristics: [CBUUID: CBCharacteristic] = [:]
    private var screenshotExpectedSize: Int?
    private var screenshotBuffer = Data()
    private var screenshotTimeout: DispatchWorkItem?
    private var scanTimeout: DispatchWorkItem?
    private var writeQueue: [PendingBLEWrite] = []
    private var writeInFlight = false
    private var activeWrite: PendingBLEWrite?

    public override init() {
        isTimeSyncEnabled = UserDefaults.standard.object(forKey: Self.timeSyncPreferenceKey) as? Bool ?? true
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "org.asteroidos.sync.ios.central"]
        )
    }

    public func startScanning() {
        guard availability == .poweredOn else { return }
        discoveredWatches = []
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
        scanTimeout?.cancel()
        scanTimeout = nil
        central.stopScan()
        if connectionState == .scanning {
            connectionState = .idle
        }
    }

    public func connect(to candidate: WatchCandidate) {
        guard availability == .poweredOn, let peripheral = peripherals[candidate.id] else { return }
        scanTimeout?.cancel()
        scanTimeout = nil
        central.stopScan()
        connectionState = .connecting
        activePeripheral = peripheral
        activeWatchName = candidate.name
        shouldReconnect = true
        UserDefaults.standard.set(candidate.id.uuidString, forKey: Self.savedWatchIdentifierKey)
        peripheral.delegate = self
        central.connect(peripheral)
    }

    public func disconnect() {
        shouldReconnect = false
        connectionState = .idle
        if let activePeripheral {
            central.cancelPeripheralConnection(activePeripheral)
        }
    }

    /// Reconnect to the previously selected watch without returning to discovery.
    public func reconnectSavedWatch() {
        guard availability == .poweredOn,
              let identifierString = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey),
              let identifier = UUID(uuidString: identifierString),
              let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else {
            return
        }
        shouldReconnect = true
        activePeripheral = peripheral
        if activeWatchName.isEmpty {
            activeWatchName = peripheral.name ?? "AsteroidOS watch"
        }
        peripheral.delegate = self
        if peripheral.state == .connected {
            connectionState = .connected
            discoverWatchServices(on: peripheral)
        } else {
            connectionState = .connecting
            central.connect(peripheral)
        }
    }

    /// Forget the selected watch and disconnect it if it is currently connected.
    public func unpair() {
        UserDefaults.standard.removeObject(forKey: Self.savedWatchIdentifierKey)
        shouldReconnect = false
        if let activePeripheral {
            central.cancelPeripheralConnection(activePeripheral)
        }
        activePeripheral = nil
        activeWatchName = ""
        connectionState = .idle
        batteryLevel = nil
        screenshotAvailable = false
        weatherAvailable = false
        watchFinderAvailable = false
        watchBridgeAvailable = false
        phoneFinderAvailable = false
        phoneFinderRequestID = nil
        screenshotData = nil
        screenshotProgress = nil
        weatherCharacteristics.removeAll()
        notificationUpdateCharacteristic = nil
        bridgeCharacteristics.removeAll()
    }

    /// Ask the watch to show AsteroidOS Sync's stock "find my watch" alert.
    /// This is a notification on the watch, not location tracking.
    public func findWatch() {
        guard let characteristic = notificationUpdateCharacteristic else { return }
        // Android serializes this Java Int as signed decimal in the XML.
        let id = "-1518444515"
        let notification = "<insert><id>\(id)</id><pn>org.asteroidos.sync.findmywatch</pn><vb>normal</vb><an>AsteroidOS Sync</an><ai>ios-watch-vibrating</ai><su>Watch finder</su><bo>The phone is searching for you!</bo></insert>"
        let remove = "<removed><id>\(id)</id></removed>"
        enqueueWrite(Data(remove.utf8), to: characteristic, failureMessage: "Could not send the watch finder alert.")
        enqueueWrite(Data(notification.utf8), to: characteristic, failureMessage: "Could not send the watch finder alert.")
    }

    /// Ask the watch to send its current screenshot using the existing GATT protocol.
    public func requestScreenshot() {
        guard let peripheral = activePeripheral,
              let characteristic = screenshotRequestCharacteristic else { return }
        screenshotData = nil
        screenshotError = nil
        screenshotExpectedSize = nil
        screenshotBuffer.removeAll(keepingCapacity: true)
        screenshotProgress = 0
        screenshotTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.screenshotProgress != nil else { return }
            self.screenshotExpectedSize = nil
            self.screenshotBuffer.removeAll(keepingCapacity: false)
            self.screenshotProgress = nil
            self.screenshotError = "The watch did not finish sending the screenshot. Try again."
        }
        screenshotTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
        write(Data([0]), to: characteristic, on: peripheral)
    }

    /// Send opaque SSH stream bytes through the optional watch bridge.
    /// Callers must use a real SSH implementation; this method only transports bytes.
    public func sendBridgeData(_ data: Data) -> Bool {
        guard data.count <= 1_048_576,
              let peripheral = activePeripheral,
              peripheral.state == .connected,
              let characteristic = bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch)],
              characteristic.properties.contains(.write) else { return false }
        let chunkSize = max(1, peripheral.maximumWriteValueLength(for: .withResponse))
        for start in stride(from: 0, to: data.count, by: chunkSize) {
            let end = min(start + chunkSize, data.count)
            enqueueWrite(data.subdata(in: start..<end), to: characteristic,
                         failureMessage: "Could not send data to the watch bridge.")
        }
        return true
    }

    /// Push the current local clock value using the wire format used by Android.
    public func synchronizeTime(date: Date = .now, calendar: Calendar = .autoupdatingCurrent) {
        guard let peripheral = activePeripheral, let characteristic = timeCharacteristic else { return }
        guard characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else {
            connectionState = .failed("The watch time characteristic is not writable.")
            return
        }
        enqueueWrite(AsteroidProtocol.Time.payload(for: date, calendar: calendar),
                     to: characteristic,
                     failureMessage: "Could not sync time with the watch.")
    }

    /// Send the existing city and five-day forecast payloads to the watch.
    public func sendWeather(city: Data, conditionIDs: Data, minimumTemperatures: Data, maximumTemperatures: Data) -> Bool {
        let payloads: [(String, Data)] = [
            (AsteroidProtocol.Weather.city, city),
            (AsteroidProtocol.Weather.conditionIDs, conditionIDs),
            (AsteroidProtocol.Weather.maximumTemperatures, maximumTemperatures),
            (AsteroidProtocol.Weather.minimumTemperatures, minimumTemperatures)
        ]
        guard let peripheral = activePeripheral,
              payloads.allSatisfy({ weatherCharacteristics[CBUUID(string: $0.0)] != nil }) else { return false }
        for (uuid, data) in payloads {
            guard let characteristic = weatherCharacteristics[CBUUID(string: uuid)] else { continue }
            enqueueWrite(data, to: characteristic, failureMessage: "Could not send weather to the watch.")
        }
        return peripheral.state == .connected
    }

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

    private func write(_ data: Data, to characteristic: CBCharacteristic, on peripheral: CBPeripheral) {
        guard peripheral.identifier == activePeripheral?.identifier else { return }
        enqueueWrite(data, to: characteristic, failureMessage: "The watch screenshot request could not be sent.")
    }

    private func enqueueWrite(_ data: Data, to characteristic: CBCharacteristic, failureMessage: String) {
        guard characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else {
            screenshotError = failureMessage
            screenshotProgress = nil
            return
        }
        writeQueue.append(PendingBLEWrite(data: data, characteristic: characteristic, failureMessage: failureMessage))
        pumpWriteQueue()
    }

    private func pumpWriteQueue() {
        guard let peripheral = activePeripheral else { return }
        while let next = writeQueue.first {
            if next.characteristic.properties.contains(.write) {
                guard !writeInFlight else { return }
                writeQueue.removeFirst()
                writeInFlight = true
                activeWrite = next
                peripheral.writeValue(next.data, for: next.characteristic, type: .withResponse)
                return
            }
            guard peripheral.canSendWriteWithoutResponse else { return }
            writeQueue.removeFirst()
            peripheral.writeValue(next.data, for: next.characteristic, type: .withoutResponse)
        }
    }

    private func receiveScreenshotChunk(_ data: Data) {
        if screenshotExpectedSize == nil {
            guard data.count == 4 else {
                screenshotTimeout?.cancel()
                screenshotTimeout = nil
                screenshotError = "The watch sent an invalid screenshot header."
                screenshotProgress = nil
                return
            }
            let size = data.enumerated().reduce(UInt32(0)) { partial, byte in
                partial | (UInt32(byte.element) << (UInt32(byte.offset) * 8))
            }
            guard size > 0, size <= 32 * 1024 * 1024 else {
                screenshotTimeout?.cancel()
                screenshotTimeout = nil
                screenshotError = "The watch reported an invalid screenshot size."
                screenshotProgress = nil
                return
            }
            screenshotExpectedSize = Int(size)
            screenshotBuffer.reserveCapacity(Int(size))
            screenshotProgress = 0
            return
        }

        guard let expectedSize = screenshotExpectedSize,
              screenshotBuffer.count + data.count <= expectedSize else {
            screenshotTimeout?.cancel()
            screenshotTimeout = nil
            screenshotExpectedSize = nil
            screenshotBuffer.removeAll(keepingCapacity: false)
            screenshotProgress = nil
            screenshotError = "The screenshot data was longer than the watch reported."
            return
        }

        screenshotBuffer.append(data)
        screenshotProgress = Double(screenshotBuffer.count) / Double(expectedSize)
        if screenshotBuffer.count == expectedSize {
            screenshotTimeout?.cancel()
            screenshotTimeout = nil
            screenshotData = screenshotBuffer
            screenshotExpectedSize = nil
            screenshotBuffer.removeAll(keepingCapacity: false)
            screenshotProgress = nil
        }
    }
}

extension AsteroidBluetoothClient: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            availability = .poweredOn
            restoreLastWatchIfAvailable()
        } else {
            availability = .unavailable
            connectionState = .idle
            activePeripheral = nil
            timeCharacteristic = nil
        }
    }

    private func restoreLastWatchIfAvailable() {
        guard activePeripheral == nil,
              let identifierString = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey),
              let identifier = UUID(uuidString: identifierString),
              let peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first else { return }
        activePeripheral = peripheral
        activeWatchName = peripheral.name ?? "AsteroidOS watch"
        shouldReconnect = true
        peripheral.delegate = self
        connectionState = .connecting
        central.connect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager,
                               willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let peripheral = restored.first else { return }
        activePeripheral = peripheral
        activeWatchName = peripheral.name ?? "AsteroidOS watch"
        shouldReconnect = true
        peripheral.delegate = self
        if peripheral.state == .connected {
            connectionState = .connected
            discoverWatchServices(on: peripheral)
        } else {
            connectionState = .connecting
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
        if UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey) == candidate.id.uuidString,
           connectionState == .connecting,
           activePeripheral == nil {
            connect(to: candidate)
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        scanTimeout?.cancel()
        scanTimeout = nil
        activePeripheral = peripheral
        activeWatchName = peripheral.name ?? activeWatchName
        shouldReconnect = true
        peripheral.delegate = self
        connectionState = .connected
        discoverWatchServices(on: peripheral)
    }

    public func centralManager(_ central: CBCentralManager,
                               didFailToConnect peripheral: CBPeripheral,
                               error: Error?) {
        connectionState = .failed(error?.localizedDescription ?? "Could not connect to the watch.")
        activePeripheral = nil
    }

    public func centralManager(_ central: CBCentralManager,
                               didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        if peripheral.identifier == activePeripheral?.identifier {
            timeCharacteristic = nil
            batteryLevel = nil
            screenshotRequestCharacteristic = nil
            notificationUpdateCharacteristic = nil
            watchFinderAvailable = false
            watchBridgeAvailable = false
            phoneFinderAvailable = false
            phoneFinderRequestID = nil
            bridgeCharacteristics.removeAll()
            screenshotAvailable = false
            weatherCharacteristics.removeAll()
            weatherAvailable = false
            writeQueue.removeAll()
            writeInFlight = false
            activeWrite = nil
            screenshotExpectedSize = nil
            screenshotBuffer.removeAll(keepingCapacity: false)
            screenshotTimeout?.cancel()
            screenshotTimeout = nil
            screenshotProgress = nil
            let savedIdentifier = UserDefaults.standard.string(forKey: Self.savedWatchIdentifierKey)
            if shouldReconnect,
               savedIdentifier == peripheral.identifier.uuidString,
               availability == .poweredOn {
                connectionState = .connecting
                activePeripheral = peripheral
                central.connect(peripheral)
            } else {
                activePeripheral = nil
                connectionState = error.map { .failed($0.localizedDescription) } ?? .idle
            }
        }
    }
}

extension AsteroidBluetoothClient: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else {
            connectionState = .failed(error?.localizedDescription ?? "Could not read watch services.")
            return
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

    public func peripheral(_ peripheral: CBPeripheral,
                           didDiscoverCharacteristicsFor service: CBService,
                           error: Error?) {
        guard error == nil, let characteristics = service.characteristics else { return }
        for characteristic in characteristics {
            if characteristic.uuid == CBUUID(string: AsteroidProtocol.Battery.level) {
                peripheral.setNotifyValue(true, for: characteristic)
                if let value = characteristic.value?.first {
                    batteryLevel = Int(value)
                }
            } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Time.set) {
                timeCharacteristic = characteristic
                if isTimeSyncEnabled {
                    synchronizeTime()
                }
            } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Screenshot.request) {
                screenshotRequestCharacteristic = characteristic
                screenshotAvailable = true
            } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Screenshot.content) {
                peripheral.setNotifyValue(true, for: characteristic)
            } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Notification.update) {
                guard characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) else { continue }
                notificationUpdateCharacteristic = characteristic
                watchFinderAvailable = true
            } else if [AsteroidProtocol.Bridge.phoneToWatch,
                       AsteroidProtocol.Bridge.watchToPhone]
                .contains(characteristic.uuid.uuidString.uppercased()) {
                bridgeCharacteristics[characteristic.uuid] = characteristic
                let bridgeIDs = [
                    CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch),
                    CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)
                ]
                watchBridgeAvailable = bridgeIDs.allSatisfy { bridgeCharacteristics[$0] != nil }
                    && bridgeCharacteristics[CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)]?.isNotifying == true
                if characteristic.uuid == CBUUID(string: AsteroidProtocol.Bridge.watchToPhone),
                   characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Notification.feedback) {
                guard characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) else { continue }
                phoneFinderAvailable = true
                peripheral.setNotifyValue(true, for: characteristic)
            } else if [AsteroidProtocol.Weather.city,
                       AsteroidProtocol.Weather.conditionIDs,
                       AsteroidProtocol.Weather.minimumTemperatures,
                       AsteroidProtocol.Weather.maximumTemperatures]
                .contains(characteristic.uuid.uuidString.uppercased()) {
                weatherCharacteristics[characteristic.uuid] = characteristic
                weatherAvailable = weatherCharacteristics.count == 4
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateNotificationStateFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard peripheral.identifier == activePeripheral?.identifier,
              characteristic.uuid == CBUUID(string: AsteroidProtocol.Bridge.watchToPhone) else { return }
        let bridgeIDs = [
            CBUUID(string: AsteroidProtocol.Bridge.phoneToWatch),
            CBUUID(string: AsteroidProtocol.Bridge.watchToPhone)
        ]
        watchBridgeAvailable = error == nil && characteristic.isNotifying
            && bridgeIDs.allSatisfy { bridgeCharacteristics[$0] != nil }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == CBUUID(string: AsteroidProtocol.Battery.level), let level = value.first {
            batteryLevel = Int(level)
        } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Screenshot.content) {
            receiveScreenshotChunk(value)
        } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Notification.feedback),
                  value.first == AsteroidProtocol.BridgeEvent.findPhone {
            phoneFinderRequestID = UUID()
        } else if characteristic.uuid == CBUUID(string: AsteroidProtocol.Bridge.watchToPhone) {
            bridgeDataReceived.send(value)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didWriteValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard peripheral.identifier == activePeripheral?.identifier else { return }
        writeInFlight = false
        if error != nil, let failed = activeWrite {
            screenshotError = failed.failureMessage
        }
        activeWrite = nil
        pumpWriteQueue()
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard peripheral.identifier == activePeripheral?.identifier else { return }
        pumpWriteQueue()
    }
}

