// SPDX-License-Identifier: GPL-3.0-or-later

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

        /// The first content notification is the image size as a
        /// little-endian UInt32, matching Android's bytesToInt.
        public static func headerSize(from data: Data) -> Int? {
            guard data.count == 4 else { return nil }
            let value = data.enumerated().reduce(UInt32(0)) { partial, byte in
                partial | (UInt32(byte.element) << (UInt32(byte.offset) * 8))
            }
            return Int(value)
        }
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

        /// Signed form of Android's 0xA57E401D find-my-watch notification id.
        public static let findWatchID = "-1518444515"

        public static func removedPayload(id: String = findWatchID) -> String {
            "<removed><id>\(id)</id></removed>"
        }

        /// Same XML field order Android's Notification.toXML produces.
        public static func findWatchPayload(id: String = findWatchID) -> String {
            "<insert><id>\(id)</id><pn>org.asteroidos.sync.findmywatch</pn><vb>normal</vb><an>AsteroidOS Sync</an><ai>ios-watch-vibrating</ai><su>Watch finder</su><bo>The phone is searching for you!</bo></insert>"
        }
    }

    /// Android's media service. Defined for protocol completeness; the iOS
    /// client deliberately does not drive it because iOS exposes no general
    /// media-session access to a BLE companion app.
    public enum Media {
        public static let service = "00007071-0000-0000-0000-00A57E401D05"
        public static let title = "00007001-0000-0000-0000-00A57E401D05"
        public static let album = "00007002-0000-0000-0000-00A57E401D05"
        public static let artist = "00007003-0000-0000-0000-00A57E401D05"
        public static let playing = "00007004-0000-0000-0000-00A57E401D05"
        public static let volume = "00007006-0000-0000-0000-00A57E401D05"
        public static let commands = "00007005-0000-0000-0000-00A57E401D05"
    }

    public enum Bridge {
        public static let service = "0000A571-0000-0000-0000-00A57E401D05"
        public static let phoneToWatch = "0000A501-0000-0000-0000-00A57E401D05"
        public static let watchToPhone = "0000A502-0000-0000-0000-00A57E401D05"
    }

    public enum BridgeEvent {
        public static let findPhone: UInt8 = 0x01
    }
}

