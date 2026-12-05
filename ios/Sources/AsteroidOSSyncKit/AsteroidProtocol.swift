// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// UUIDs and wire formats used by the existing AsteroidOS Sync Android app.
/// Keep these values stable unless the watch firmware protocol changes too.
public enum AsteroidProtocol {
    public static let advertisedService = "00000000-0000-0000-0000-00A57E401D05"

    public enum Battery {
        public static let service = "0000180F-0000-1000-8000-00805F9B34FB"
        public static let level = "00002A19-0000-1000-8000-00805F9B34FB"
    }

    public enum Time {
        public static let service = "00005071-0000-0000-0000-00A57E401D05"
        public static let set = "00005001-0000-0000-0000-00A57E401D05"

        /// Android sends year-1900, zero-based month, day, hour, minute, second.
        public static func payload(for date: Date = .now, calendar: Calendar = .autoupdatingCurrent) -> Data {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let values = [
                UInt8(truncatingIfNeeded: (parts.year ?? 1900) - 1900),
                UInt8(truncatingIfNeeded: (parts.month ?? 1) - 1),
                UInt8(truncatingIfNeeded: parts.day ?? 1),
                UInt8(truncatingIfNeeded: parts.hour ?? 0),
                UInt8(truncatingIfNeeded: parts.minute ?? 0),
                UInt8(truncatingIfNeeded: parts.second ?? 0)
            ]
            return Data(values)
        }
    }

    public enum Screenshot {
        public static let service = "00006071-0000-0000-0000-00A57E401D05"
        public static let request = "00006001-0000-0000-0000-00A57E401D05"
        public static let content = "00006002-0000-0000-0000-00A57E401D05"
    }

    public enum Weather {
        public static let service = "00008071-0000-0000-0000-00A57E401D05"
        public static let city = "00008001-0000-0000-0000-00A57E401D05"
        public static let conditionIDs = "00008002-0000-0000-0000-00A57E401D05"
        public static let minimumTemperatures = "00008003-0000-0000-0000-00A57E401D05"
        public static let maximumTemperatures = "00008004-0000-0000-0000-00A57E401D05"
    }

    public enum Notification {
        public static let service = "00009071-0000-0000-0000-00A57E401D05"
        public static let update = "00009001-0000-0000-0000-00A57E401D05"
        public static let feedback = "00009002-0000-0000-0000-00A57E401D05"
    }

    public enum Bridge {
        public static let service = "0000A571-0000-0000-0000-00A57E401D05"
        public static let phoneToWatch = "0000A501-0000-0000-0000-00A57E401D05"
        public static let watchToPhone = "0000A502-0000-0000-0000-00A57E401D05"
        public static let events = "0000A503-0000-0000-0000-00A57E401D05"
        public static let findPhoneEvent: UInt8 = 0x01
    }
}

