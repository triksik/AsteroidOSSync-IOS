// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Fake watch/Bluetooth states for UI debugging in the simulator, where
/// there is no Bluetooth and the real client can only report `.unsupported`.
///
/// DEBUG builds only: `DebugUIFlags.state` / `.page` always return `nil`
/// in Release, so shipped behavior is unchanged. See the "Debug UI flags"
/// section of ios/PORTING_REVIEW.md for the full table and examples.
public enum DebugUIState: String, CaseIterable {
    /// Scan screen, searching, no watches found yet.
    case scanEmpty = "scan-empty"
    /// Scan screen with a fake discovered-watches list.
    case scanFound = "scan-found"
    /// Watch-detail screen in the connecting state; completes to
    /// `connected` after a few seconds, like a slow real connection.
    case connecting
    /// Watch-detail screen, connected, battery and features available.
    case connected
    /// Watch-detail screen, disconnected; the connect button reconnects.
    case disconnected
    /// Scan screen with Bluetooth powered off.
    case bluetoothOff = "bluetooth-off"
    /// Scan screen with Bluetooth permission denied.
    case unauthorized
    /// Scan screen on a device without Bluetooth Low Energy.
    case unsupported
    /// Watch-detail screen showing a connection failure.
    case failed

    /// Whether this state shows the watch-detail screen rather than scan.
    public var showsWatchDetails: Bool {
        switch self {
        case .connecting, .connected, .disconnected, .failed:
            return true
        case .scanEmpty, .scanFound, .bluetoothOff, .unauthorized, .unsupported:
            return false
        }
    }
}

/// Sheets that can be auto-presented at launch for UI debugging.
public enum DebugUIPage: String, CaseIterable {
    case weather
    case ssh
}

/// Reads the debug UI flags from, in priority order:
/// 1. launch arguments: `--debug-ui=<state>` / `--debug-page=<page>`
///    (the two-token form `--debug-ui <state>` also works),
/// 2. environment: `DEBUG_UI_STATE` / `DEBUG_UI_PAGE`
///    (via `SIMCTL_CHILD_DEBUG_UI_STATE=... xcrun simctl launch ...`),
/// 3. UserDefaults: `debugUIState` / `debugUIPage`
///    (via `xcrun simctl spawn <device> defaults write
///    org.asteroidos.sync.ios debugUIState -string connected`).
public enum DebugUIFlags {
    public static var state: DebugUIState? {
        #if DEBUG
        return resolveValue(argumentName: "--debug-ui",
                            environmentKey: "DEBUG_UI_STATE",
                            defaultsKey: "debugUIState")
            .flatMap(DebugUIState.init(rawValue:))
        #else
        return nil
        #endif
    }

    public static var page: DebugUIPage? {
        #if DEBUG
        return resolveValue(argumentName: "--debug-page",
                            environmentKey: "DEBUG_UI_PAGE",
                            defaultsKey: "debugUIPage")
            .flatMap(DebugUIPage.init(rawValue:))
        #else
        return nil
        #endif
    }

    /// Pure resolution helper (not DEBUG-gated, so it stays unit-testable);
    /// only the `state` / `page` entry points above are gated.
    static func resolveValue(argumentName: String,
                             environmentKey: String,
                             defaultsKey: String,
                             arguments: [String] = ProcessInfo.processInfo.arguments,
                             environment: [String: String] = ProcessInfo.processInfo.environment,
                             defaults: UserDefaults = .standard) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument.hasPrefix(argumentName + "=") {
                return normalized(String(argument.dropFirst(argumentName.count + 1)))
            }
            if argument == argumentName, index + 1 < arguments.count {
                return normalized(arguments[index + 1])
            }
        }
        if let value = normalized(environment[environmentKey]) {
            return value
        }
        return normalized(defaults.string(forKey: defaultsKey))
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}
