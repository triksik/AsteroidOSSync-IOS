// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

@main
struct AsteroidOSSyncApp: App {
    @StateObject private var bluetooth = AsteroidBluetoothClient()

    var body: some Scene {
        WindowGroup {
            ContentView(bluetooth: bluetooth)
        }
    }
}

