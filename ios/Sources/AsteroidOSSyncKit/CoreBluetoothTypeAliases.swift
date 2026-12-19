// SPDX-License-Identifier: GPL-3.0-or-later
//
// CoreBluetoothMock (Nordic) type aliases, trimmed to what this module
// uses. On a physical device every CBM type forwards to the native
// CoreBluetooth equivalent; in the simulator (or with forceMock) a mock
// implementation talks to CBMPeripheralSpec devices defined in tests.
// This is what lets CI exercise scan/connect/GATT without a radio:
// the iOS simulator has no Bluetooth at all.

import CoreBluetoothMock

public typealias CBCentralManagerFactory = CBMCentralManagerFactory
public typealias CBUUID = CBMUUID
public typealias CBCentralManager = CBMCentralManager
public typealias CBCentralManagerDelegate = CBMCentralManagerDelegate
public typealias CBPeripheral = CBMPeripheral
public typealias CBPeripheralDelegate = CBMPeripheralDelegate
public typealias CBService = CBMService
public typealias CBCharacteristic = CBMCharacteristic

public let CBCentralManagerScanOptionAllowDuplicatesKey =
    CBMCentralManagerScanOptionAllowDuplicatesKey
public let CBCentralManagerOptionRestoreIdentifierKey =
    CBMCentralManagerOptionRestoreIdentifierKey
public let CBCentralManagerRestoredStatePeripheralsKey =
    CBMCentralManagerRestoredStatePeripheralsKey
public let CBCentralManagerRestoredStateScanServicesKey =
    CBMCentralManagerRestoredStateScanServicesKey
public let CBAdvertisementDataLocalNameKey =
    CBMAdvertisementDataLocalNameKey
