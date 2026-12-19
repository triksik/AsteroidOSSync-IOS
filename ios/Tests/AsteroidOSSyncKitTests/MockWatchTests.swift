// SPDX-License-Identifier: GPL-3.0-or-later
//
// Mock AsteroidOS watch harness (CoreBluetoothMock). The iOS simulator
// has no Bluetooth, so these tests drive the client's real central code
// against a simulated peripheral exposing the same GATT surface as
// asteroid-btsyncd: advertised service 00a57e401d05 plus Battery, Time,
// Screenshot, Weather, Notification and Bridge services (UUIDs from
// AsteroidProtocol, i.e. exactly what the app discovers).
//
// Runs on the macOS CI host via `swift test` (forceMockBluetooth) and
// would equally run in an iOS simulator. It proves logic, not radio:
// pairing/bonding, background wake and real-watch quirks still need
// hardware.

import Combine
import CoreBluetoothMock
import XCTest
@testable import AsteroidOSSyncKit

/// Scripted watch behaviour: records every write, answers battery reads,
/// streams a fake screenshot on request, echoes bridge bytes, and can
/// push battery / find-my-phone notifications on demand.
final class MockWatchDelegate: CBMPeripheralSpecDelegate {
    private(set) var writes: [(uuid: String, data: Data)] = []
    private(set) var subscriptions: [String] = []
    var batteryLevel: UInt8 = 73
    /// Deterministic fake screenshot payload (not a real image).
    let screenshotPayload = Data((0..<64).map { UInt8($0) })

    private weak var spec: CBMPeripheralSpec?

    func writes(for uuid: String) -> [Data] {
        writes.filter { $0.uuid == uuid }.map(\.data)
    }

    func peripheralDidReceiveConnectionRequest(_ peripheral: CBMPeripheralSpec)
        -> Result<Void, Error> {
        spec = peripheral
        return .success(())
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveReadRequestFor characteristic: CBMCharacteristicMock)
        -> Result<Data, Error> {
        guard characteristic.uuid.uuidString.uppercased() == AsteroidProtocol.Battery.level else {
            return .failure(CBMATTError(.readNotPermitted))
        }
        return .success(Data([batteryLevel]))
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveWriteRequestFor characteristic: CBMCharacteristicMock,
                    data: Data) -> Result<Void, Error> {
        record(peripheral, characteristic, data)
        return .success(())
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveWriteCommandFor characteristic: CBMCharacteristicMock,
                    data: Data) {
        record(peripheral, characteristic, data)
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveSetNotifyRequest enabled: Bool,
                    for characteristic: CBMCharacteristicMock) -> Result<Void, Error> {
        if enabled {
            subscriptions.append(characteristic.uuid.uuidString.uppercased())
        }
        return .success(())
    }

    private func record(_ peripheral: CBMPeripheralSpec,
                        _ characteristic: CBMCharacteristicMock, _ data: Data) {
        let uuid = characteristic.uuid.uuidString.uppercased()
        writes.append((uuid, data))
        switch uuid {
        case AsteroidProtocol.Screenshot.request:
            // btsyncd answers with a 4-byte little-endian size header,
            // then the image in notification-sized chunks.
            let payload = screenshotPayload
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                var header = Data(count: 4)
                header.withUnsafeMutableBytes {
                    $0.storeBytes(of: UInt32(payload.count).littleEndian, as: UInt32.self)
                }
                peripheral.simulateValueUpdate(
                    header, for: MockWatch.characteristic(AsteroidProtocol.Screenshot.content))
                for start in stride(from: 0, to: payload.count, by: 20) {
                    peripheral.simulateValueUpdate(
                        payload.subdata(in: start..<min(start + 20, payload.count)),
                        for: MockWatch.characteristic(AsteroidProtocol.Screenshot.content))
                }
            }
        case AsteroidProtocol.Bridge.phoneToWatch:
            // Echo bridge bytes back as the watch-to-phone stream.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                peripheral.simulateValueUpdate(
                    data, for: MockWatch.characteristic(AsteroidProtocol.Bridge.watchToPhone))
            }
        default:
            break
        }
    }

    /// Push a battery notification as the watch would on level change.
    func simulateBatteryChange(to level: UInt8) {
        batteryLevel = level
        spec?.simulateValueUpdate(
            Data([level]), for: MockWatch.characteristic(AsteroidProtocol.Battery.level))
    }

    /// Push the find-my-phone event on the notification feedback channel.
    func simulateFindPhone() {
        spec?.simulateValueUpdate(
            Data([AsteroidProtocol.BridgeEvent.findPhone]),
            for: MockWatch.characteristic(AsteroidProtocol.Notification.feedback))
    }
}

enum MockWatch {
    static let identifier = UUID(uuidString: "00000000-0000-4000-8000-0000000000A5")!
    static let name = "Mock AsteroidOS watch"

    private static var characteristicsByUUID: [String: CBMCharacteristicMock] = [:]

    static func characteristic(_ uuid: String) -> CBMCharacteristicMock {
        characteristicsByUUID[uuid]!
    }

    private static func makeCharacteristic(
        _ uuid: String, _ properties: CBMCharacteristicProperties
    ) -> CBMCharacteristicMock {
        let needsCCCD = properties.contains(.notify) || properties.contains(.indicate)
        let characteristic = needsCCCD
            ? CBMCharacteristicMock(
                type: CBMUUID(string: uuid), properties: properties,
                descriptors: CBMClientCharacteristicConfigurationDescriptorMock())
            : CBMCharacteristicMock(type: CBMUUID(string: uuid), properties: properties)
        characteristicsByUUID[uuid] = characteristic
        return characteristic
    }

    private static func service(_ uuid: String,
                                _ characteristics: [CBMCharacteristicMock]) -> CBMServiceMock {
        CBMServiceMock(type: CBMUUID(string: uuid), primary: true,
                       characteristics: characteristics)
    }

    /// Fresh spec per test: characteristic mocks carry state, so they
    /// must not be shared across simulations.
    static func makeSpec(delegate: MockWatchDelegate) -> CBMPeripheralSpec {
        characteristicsByUUID = [:]
        let services = [
            service(AsteroidProtocol.Battery.service, [
                makeCharacteristic(AsteroidProtocol.Battery.level, [.read, .notify])
            ]),
            service(AsteroidProtocol.Time.service, [
                makeCharacteristic(AsteroidProtocol.Time.set, [.write])
            ]),
            service(AsteroidProtocol.Screenshot.service, [
                makeCharacteristic(AsteroidProtocol.Screenshot.request, [.write]),
                makeCharacteristic(AsteroidProtocol.Screenshot.content, [.notify])
            ]),
            service(AsteroidProtocol.Weather.service, [
                makeCharacteristic(AsteroidProtocol.Weather.city, [.write]),
                makeCharacteristic(AsteroidProtocol.Weather.conditionIDs, [.write]),
                makeCharacteristic(AsteroidProtocol.Weather.minimumTemperatures, [.write]),
                makeCharacteristic(AsteroidProtocol.Weather.maximumTemperatures, [.write])
            ]),
            service(AsteroidProtocol.Notification.service, [
                makeCharacteristic(AsteroidProtocol.Notification.update, [.write]),
                makeCharacteristic(AsteroidProtocol.Notification.feedback, [.notify])
            ]),
            service(AsteroidProtocol.Bridge.service, [
                makeCharacteristic(AsteroidProtocol.Bridge.phoneToWatch, [.write]),
                makeCharacteristic(AsteroidProtocol.Bridge.watchToPhone, [.notify])
            ])
        ]
        return CBMPeripheralSpec
            .simulatePeripheral(identifier: identifier, proximity: .near)
            .advertising(
                advertisementData: [
                    CBMAdvertisementDataLocalNameKey: name,
                    CBMAdvertisementDataServiceUUIDsKey: [
                        CBMUUID(string: AsteroidProtocol.advertisedService)
                    ],
                    CBMAdvertisementDataIsConnectable: true as NSNumber
                ],
                withInterval: 0.05)
            .connectable(name: name, services: services, delegate: delegate,
                         connectionInterval: 0.05, mtu: 251)
            .build()
    }
}

@MainActor
final class MockWatchTests: XCTestCase {
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() {
        super.setUp()
        CBMCentralManagerMock.tearDownSimulation()
        // No saved watch: connection must come from scanning, and a
        // stale identifier must not trigger auto-reconnect.
        UserDefaults.standard.removeObject(forKey: "savedWatchIdentifier")
        UserDefaults.standard.set(true, forKey: "timeSyncEnabled")
    }

    override func tearDown() {
        cancellables.removeAll()
        CBMCentralManagerMock.tearDownSimulation()
        UserDefaults.standard.removeObject(forKey: "savedWatchIdentifier")
        super.tearDown()
    }

    /// Poll a main-actor condition; BLE callbacks are asynchronous.
    private func waitUntil(_ description: String, timeout: TimeInterval = 10,
                           _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for: \(description)")
                return
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testScanConnectDiscoverSubscribeReadWrite() async {
        let watch = MockWatchDelegate()
        CBMCentralManagerMock.simulatePeripherals([MockWatch.makeSpec(delegate: watch)])
        CBMCentralManagerMock.simulateInitialState(.poweredOn)

        let client = AsteroidBluetoothClient(forceMockBluetooth: true)
        await waitUntil("Bluetooth powered on") { client.availability == .poweredOn }

        // Scan: the advertised 00a57e401d05 service must surface the watch.
        client.startScanning()
        await waitUntil("watch discovered") { !client.discoveredWatches.isEmpty }
        XCTAssertEqual(client.discoveredWatches.first?.name, MockWatch.name)
        XCTAssertEqual(client.discoveredWatches.first?.id, MockWatch.identifier)

        // Connect + service/characteristic discovery + subscriptions.
        client.connect(to: client.discoveredWatches[0])
        await waitUntil("connected") { client.connectionState == .connected }
        await waitUntil("features available") {
            client.screenshotAvailable && client.weatherAvailable
                && client.watchFinderAvailable && client.watchBridgeAvailable
                && client.phoneFinderAvailable
        }
        for uuid in [AsteroidProtocol.Battery.level,
                     AsteroidProtocol.Screenshot.content,
                     AsteroidProtocol.Notification.feedback,
                     AsteroidProtocol.Bridge.watchToPhone] {
            XCTAssertTrue(watch.subscriptions.contains(uuid),
                          "missing subscription to \(uuid)")
        }

        // Battery: initial read, then a pushed notification.
        await waitUntil("battery read") { client.batteryLevel == 73 }
        watch.simulateBatteryChange(to: 66)
        await waitUntil("battery notification") { client.batteryLevel == 66 }

        // Time sync fires automatically on discovery (preference on).
        await waitUntil("time write") {
            !watch.writes(for: AsteroidProtocol.Time.set).isEmpty
        }
        XCTAssertEqual(watch.writes(for: AsteroidProtocol.Time.set).first?.count, 6)

        // Weather: all four characteristics written, acknowledged.
        let weatherOK = await client.sendWeather(
            city: Data("Rome".utf8),
            conditionIDs: Data(count: 10),
            minimumTemperatures: Data(count: 10),
            maximumTemperatures: Data(count: 10))
        XCTAssertTrue(weatherOK)
        for uuid in [AsteroidProtocol.Weather.city,
                     AsteroidProtocol.Weather.conditionIDs,
                     AsteroidProtocol.Weather.minimumTemperatures,
                     AsteroidProtocol.Weather.maximumTemperatures] {
            XCTAssertFalse(watch.writes(for: uuid).isEmpty, "no weather write to \(uuid)")
        }

        // Find-my-watch: removed + insert payloads, in order.
        client.findWatch()
        await waitUntil("find-watch writes") {
            watch.writes(for: AsteroidProtocol.Notification.update).count == 2
        }
        let findWrites = watch.writes(for: AsteroidProtocol.Notification.update)
        XCTAssertEqual(String(data: findWrites[0], encoding: .utf8),
                       AsteroidProtocol.Notification.removedPayload())
        XCTAssertEqual(String(data: findWrites[1], encoding: .utf8),
                       AsteroidProtocol.Notification.findWatchPayload())

        // Find-my-phone: feedback notification surfaces a request.
        XCTAssertNil(client.phoneFinderRequestID)
        watch.simulateFindPhone()
        await waitUntil("find-phone request") { client.phoneFinderRequestID != nil }

        // Bridge: bytes written phone->watch echo back watch->phone.
        var bridgeReceived = Data()
        client.bridgeDataReceived
            .sink { bridgeReceived.append($0) }
            .store(in: &cancellables)
        XCTAssertTrue(client.sendBridgeData(Data("ping".utf8)))
        await waitUntil("bridge echo") { bridgeReceived == Data("ping".utf8) }

        // Screenshot: request write, header + chunks reassembled.
        client.requestScreenshot()
        await waitUntil("screenshot downloaded") { client.screenshotData != nil }
        XCTAssertEqual(client.screenshotData, watch.screenshotPayload)
        XCTAssertEqual(watch.writes(for: AsteroidProtocol.Screenshot.request), [Data([0])])

        // Clean disconnect: state and feature flags reset.
        client.disconnect()
        await waitUntil("disconnected") { client.connectionState == .idle }
        XCTAssertFalse(client.screenshotAvailable)
        XCTAssertNil(client.batteryLevel)
    }

    func testScanFindsNothingWhenWatchOutOfRange() async {
        let watch = MockWatchDelegate()
        let spec = MockWatch.makeSpec(delegate: watch)
        spec.simulateProximityChange(.outOfRange)
        CBMCentralManagerMock.simulatePeripherals([spec])
        CBMCentralManagerMock.simulateInitialState(.poweredOn)

        let client = AsteroidBluetoothClient(forceMockBluetooth: true)
        await waitUntil("Bluetooth powered on") { client.availability == .poweredOn }
        client.startScanning()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(client.discoveredWatches.isEmpty)
        client.stopScanning()
        XCTAssertEqual(client.connectionState, .idle)
    }
}
