// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AsteroidOSSyncKit

final class AsteroidOSSyncKitTests: XCTestCase {
    func testTimePayloadMatchesAndroidEncoding() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13,
                                                      hour: 9, minute: 45, second: 30))!
        XCTAssertEqual([UInt8](AsteroidProtocol.Time.payload(for: date, calendar: calendar)),
                       [126, 11, 13, 9, 45, 30])
    }

    func testScreenshotHeaderIsLittleEndian() {
        XCTAssertEqual(AsteroidProtocol.Screenshot.headerSize(from: Data([0x00, 0x10, 0x00, 0x00])), 4096)
        XCTAssertNil(AsteroidProtocol.Screenshot.headerSize(from: Data([0x00, 0x10])))
        XCTAssertNil(AsteroidProtocol.Screenshot.headerSize(from: Data()))
    }

    func testFindWatchPayloadMatchesAndroidXML() {
        XCTAssertEqual(AsteroidProtocol.Notification.removedPayload(),
                       "<removed><id>-1518444515</id></removed>")
        let payload = AsteroidProtocol.Notification.findWatchPayload()
        XCTAssertTrue(payload.hasPrefix("<insert><id>-1518444515</id><pn>org.asteroidos.sync.findmywatch</pn>"))
        XCTAssertTrue(payload.hasSuffix("<bo>The phone is searching for you!</bo></insert>"))
    }

    func testWeatherParseEncodesFiveDaysBigEndian() throws {
        // Five days, one afternoon record each, city timezone UTC.
        var records: [String] = []
        for day in 0..<5 {
            let timestamp = 1_767_225_600 + day * 86_400 + 12 * 3_600 // 2026-01-01 12:00 UTC + day
            records.append("""
            {"dt": \(timestamp), "main": {"temp": \(10 + day).0}, "weather": [{"id": \(800 + day)}]}
            """)
        }
        let json = """
        {"city": {"name": "Rome", "timezone": 0}, "list": [\(records.joined(separator: ","))]}
        """
        let payload = try WeatherForecast.parse(Data(json.utf8))
        XCTAssertEqual(String(data: payload.city, encoding: .utf8), "Rome")
        XCTAssertEqual(payload.conditionIDs.count, 10)
        XCTAssertEqual(payload.minimumTemperatures.count, 10)
        XCTAssertEqual(payload.maximumTemperatures.count, 10)
        // 800 = 0x0320 big-endian; first temp 10 = 0x000A.
        XCTAssertEqual([UInt8](payload.conditionIDs.prefix(2)), [0x03, 0x20])
        XCTAssertEqual([UInt8](payload.maximumTemperatures.prefix(2)), [0x00, 0x0A])
    }

    func testWeatherParseFallsBackToLastConditionWhenNoAfternoonRecord() throws {
        var records: [String] = []
        for day in 0..<5 {
            let timestamp = 1_767_225_600 + day * 86_400 + 21 * 3_600 // 21:00 UTC
            records.append("""
            {"dt": \(timestamp), "main": {"temp": -3.4}, "weather": [{"id": 601}]}
            """)
        }
        let json = """
        {"city": {"name": "Oslo", "timezone": 0}, "list": [\(records.joined(separator: ","))]}
        """
        let payload = try WeatherForecast.parse(Data(json.utf8))
        // 601 = 0x0259, present even though the only record is after noon
        // selection would also catch it; min temp -3 = 0xFFFD.
        XCTAssertEqual([UInt8](payload.conditionIDs.prefix(2)), [0x02, 0x59])
        XCTAssertEqual([UInt8](payload.minimumTemperatures.prefix(2)), [0xFF, 0xFD])
    }

    func testWeatherParseRejectsShortForecast() {
        let json = """
        {"city": {"name": "Rome", "timezone": 0}, "list": [
          {"dt": 1767225600, "main": {"temp": 10.0}, "weather": [{"id": 800}]}
        ]}
        """
        XCTAssertThrowsError(try WeatherForecast.parse(Data(json.utf8))) { error in
            XCTAssertEqual(error as? WeatherForecastError, .noForecast)
        }
    }

    func testWeatherParseRejectsGarbage() {
        XCTAssertThrowsError(try WeatherForecast.parse(Data("not json".utf8))) { error in
            XCTAssertEqual(error as? WeatherForecastError, .invalidResponse)
        }
    }

    func testDebugUIFlagResolutionPrecedence() {
        let defaults = UserDefaults(suiteName: "DebugUIFlagsTests")!
        defaults.removePersistentDomain(forName: "DebugUIFlagsTests")
        defaults.set("disconnected", forKey: "debugUIState")

        // UserDefaults is the fallback.
        XCTAssertEqual(
            DebugUIFlags.resolveValue(argumentName: "--debug-ui",
                                      environmentKey: "DEBUG_UI_STATE",
                                      defaultsKey: "debugUIState",
                                      arguments: ["AsteroidOSSync"],
                                      environment: [:],
                                      defaults: defaults),
            "disconnected")
        // Environment beats UserDefaults.
        XCTAssertEqual(
            DebugUIFlags.resolveValue(argumentName: "--debug-ui",
                                      environmentKey: "DEBUG_UI_STATE",
                                      defaultsKey: "debugUIState",
                                      arguments: ["AsteroidOSSync"],
                                      environment: ["DEBUG_UI_STATE": " Connected "],
                                      defaults: defaults),
            "connected")
        // Launch argument beats both, in = and two-token forms.
        XCTAssertEqual(
            DebugUIFlags.resolveValue(argumentName: "--debug-ui",
                                      environmentKey: "DEBUG_UI_STATE",
                                      defaultsKey: "debugUIState",
                                      arguments: ["AsteroidOSSync", "--debug-ui=scan-found"],
                                      environment: ["DEBUG_UI_STATE": "connected"],
                                      defaults: defaults),
            "scan-found")
        XCTAssertEqual(
            DebugUIFlags.resolveValue(argumentName: "--debug-page",
                                      environmentKey: "DEBUG_UI_PAGE",
                                      defaultsKey: "debugUIPage",
                                      arguments: ["AsteroidOSSync", "--debug-page", "ssh"],
                                      environment: [:],
                                      defaults: defaults),
            "ssh")
        // Nothing set (or blank) resolves to nil, unknown values stay
        // unknown so the enum lookup rejects them.
        XCTAssertNil(DebugUIFlags.resolveValue(argumentName: "--debug-ui",
                                               environmentKey: "DEBUG_UI_STATE",
                                               defaultsKey: "missing",
                                               arguments: ["AsteroidOSSync"],
                                               environment: ["DEBUG_UI_STATE": "  "],
                                               defaults: defaults))
        XCTAssertNil(DebugUIState(rawValue: "bogus"))
        defaults.removePersistentDomain(forName: "DebugUIFlagsTests")
    }

    func testDebugUIStateScreenMapping() {
        XCTAssertFalse(DebugUIState.scanEmpty.showsWatchDetails)
        XCTAssertFalse(DebugUIState.scanFound.showsWatchDetails)
        XCTAssertFalse(DebugUIState.bluetoothOff.showsWatchDetails)
        XCTAssertTrue(DebugUIState.connecting.showsWatchDetails)
        XCTAssertTrue(DebugUIState.connected.showsWatchDetails)
        XCTAssertTrue(DebugUIState.disconnected.showsWatchDetails)
        XCTAssertTrue(DebugUIState.failed.showsWatchDetails)
    }
}
