# AsteroidOS Sync iOS port review

The iOS version is a separate native Swift app under `ios/`; the existing Android app in `app/` remains buildable and available.

## Port progress

The first native iOS app slice is in place: foreground watch scanning and selection, saved-watch reconnect, battery notifications, time sync on connection/foreground/clock changes, screenshot transfer and Photos save, and five-day weather sync using the watch's existing characteristic encoding. Weather accepts the user's OpenWeather API key in Keychain and can use a one-shot current-location fix; configured weather sync runs on connection, foreground entry, and periodically while the app is active. iOS does not guarantee a repeating task while the app is suspended. CI compiles the app and runs package unit tests on a hosted Mac, but BLE behavior has not been exercised against a physical watch.

## Feature mapping

| Android feature | iOS path | Feasibility and caveats |
| --- | --- | --- |
| Find and connect to AsteroidOS watch; remember selected watch | Core Bluetooth central with in-app picker (AccessorySetupKit is not implemented; it would need an entitlement and Info.plist keys) | Implemented. iOS owns the BLE connection lifecycle. Background BLE events can wake the app, but iOS does not allow an always-running service. Scanning, reconnect, and state restoration are designed around suspension. |
| Connection status and watch battery | Core Bluetooth service discovery and Battery Service notifications | Feasible. The app can show battery while connected and refresh after reconnect. |
| Clock and timezone sync | Send the existing six-byte time payload on connection, foreground, and significant clock/timezone changes | Feasible. iOS will not provide Android-style exact daily alarms while suspended, so periodic refresh must be best effort. |
| Weather, city, five-day forecast | Core Location plus an HTTPS forecast provider; reuse the current AsteroidOS weather characteristic encoding | Implemented with user-supplied OpenWeather API key stored in Keychain and one-shot current location. Automatic sync runs on watch connection, app foreground entry, and periodically while active. Background refresh is system controlled; no built-in provider key is copied from Android. |
| Watch screenshot download and save | Preserve the watch screenshot request/transfer protocol; receive over BLE and save through Photos APIs | Implemented with Android-compatible header/reassembly, subject to iOS BLE payload/transfer limits and explicit Photos access. Still needs checking against watch firmware. |
| Forward notifications from other apps | The watch implements Apple's Notification Center Service (ANCS) and receives iPhone notifications directly after BLE pairing | This does not require the iOS app to inspect Notification Center or relay notification contents. AsteroidOS documentation says iPhone users must pair through a BLE scanner/communication app such as nRF Connect because BLE-only watches do not appear in iOS Bluetooth Settings. Verify this pairing and notification flow on the target watch. The Android custom notification GATT profile is not the iPhone notification path. |
| SSH shell over BLE and install `.ipk` apps | Watch-side GATT-to-SSH service, pinned iOS SSH client, Wi-Fi bootstrap, and confirmed package upload/install | Source is present on both sides and the watch patches are apply-checked against the pinned upstream commit in CI, but no watch image has been built. No hardware/device-image validation exists yet. The installer requires a package for the exact watch image and an account allowed to run `opkg`. |
| Incoming call notification and answer/reject | The watch receives calls through native ANCS; the ANCS patches expose the advertised positive/negative actions as notification buttons | Source patches now fetch the action labels and invoke ANCS Perform Notification Action. Apple says these actions may answer or decline a call. It still needs an AsteroidOS build and phone/watch validation; it does not route call audio to the watch. |
| Media title/artist, playback state, play/pause/skip, volume | No general system-wide iOS equivalent for a BLE companion app | Android reads other apps’ media sessions and can control them. iOS remote-command APIs are for the app that owns the active Now Playing session; they do not let this companion enumerate/control arbitrary players. A separate supported accessory audio control path or integrations with specific media apps would be needed. |
| Change iPhone ringer/silent mode when watch connects | No supported public API to read or change the iPhone’s hardware silent/ringer state | The Android feature that silences the phone and later restores its prior ringer mode cannot be ported. An in-app setting can only affect this app’s own behavior. |
| Per-app notification settings | Apple’s notification forwarding setup and settings UI | The current Android app list is based on installed Android packages. iOS does not expose a general installed-app inventory; the system selection UI is the appropriate replacement if accessory notification forwarding is available. |
| Find my watch | Implemented using the existing Notification Update characteristic | Sends the same replace-then-insert notification as Android. It makes the watch display/vibrate for the alert; it does not locate the watch or report its location. |
| Stay connected after reboot / automatic startup | Core Bluetooth background mode and state restoration | Partial. iOS can wake an app for certain Bluetooth events, but does not support Android’s persistent foreground service or unrestricted boot receiver. Reconnect and scheduled sync are best effort. |

## Requested feature status

- **iPhone notifications on the watch:** use AsteroidOS's built-in ANCS support. The tester pairs the watch to iPhone through a BLE scanner/communication app; the iOS companion does not need notification-reading access or a relay service.
- **Find my watch:** implemented through the stock notification GATT profile. The alert is not GPS tracking and does not provide a remote sounder.
- **Find my phone:** the experimental watch launcher app invokes a new daemon D-Bus method, which emits the `0x01` feedback event; the iOS app responds with a local alert. This patch and app have not been built or tested on a device.
- **SSH over BLE and `.ipk` sideloading:** an experimental watch patch, SSH client, Wi-Fi bootstrap, host-key pinning, and confirmed package installer are present. They still need a successful watch-image build and hardware validation. The bridge is not in stock profiles and must be installed per image/device.
- **Answer/reject calls:** the watch-side ANCS patch invokes only positive/negative actions that iOS advertises for an incoming-call notification; Apple describes these actions as possibly answering or declining the call. This is separate from the iOS companion app controlling Phone.app.
- **Call audio:** the watch needs classic Bluetooth HFP plus working microphone, speaker, and audio routing. AsteroidOS defaults to BLE-only Bluetooth; no HFP audio integration has been added or validated for a device.
- **Siri on the watch:** needs watch-side microphone/audio and a supported iPhone assistant trigger path. The current BLE sync protocol has none, and an iOS companion app cannot silently launch Siri or provide a general Siri remote-control API.

The UI exposes package installation, but broad support must wait for watch-image builds and physical validation. The watch notification UI patch adds ANCS call action buttons. Call audio and Siri remain unimplemented until AsteroidOS and the target hardware provide the required profiles.

## Recommended delivery order

1. Establish a native Swift app and a shared protocol layer. Preserve the existing UUIDs and byte encodings.
2. Deliver a foreground connection flow with watch selection, connection state, battery, and time sync. Add Bluetooth state restoration after foreground behavior is stable.
3. Validate screenshot transfer and automatic weather sync on a real watch, including location permission and user API-key setup.
4. Verify the watch's built-in ANCS pairing and notification flow with an iPhone; test the positive/negative call action path and document the BLE pairing requirement for testers.
5. Apply the experimental daemon patch to the pinned AsteroidOS source, build the selected device image, then validate Wi-Fi bootstrap, host-key pinning, BLE SSH, and `.ipk` installation on that watch.
6. Remove or redesign Android-only media-session, call-state, and system-ringer behaviors. Do not present them as supported until a concrete iOS-supported transport or service exists.

## Distribution target: AltStore Classic (no paid developer account)

The no-fee path is AltStore Classic, not AltStore PAL. Classic does not require Apple notarization or a paid Apple Developer Program membership. Each user installs and signs the app with their own Apple Account through AltServer. A free Apple account is limited to three active sideloaded apps per device, and provisioning expires after seven days, so the app must be refreshed regularly from AltServer. Classic supports distribution worldwide but has fewer available app entitlements than PAL; entitlement-dependent functionality needs to be checked before release.

GitHub Actions macOS runners can build and package an IPA for testing. A hosted runner cannot test BLE against a physical watch. The end user’s iPhone and AsteroidOS watch are still needed for hardware testing.

## Protocol facts confirmed from the Android source

- Scan filter UUID: `00000000-0000-0000-0000-00A57E401D05`.
- Battery service/characteristic: Bluetooth SIG `180F` / `2A19`.
- Time service/characteristic: `00005071-0000-0000-0000-00A57E401D05` / `00005001-0000-0000-0000-00A57E401D05`.
- Time payload: six bytes: year minus 1900, zero-based month, day, 24-hour, minute, second, in the watch’s existing format.
- Other custom service UUIDs are listed in the Android `AsteroidUUIDS` class. Their payload encodings must be carried over without changing firmware expectations.

## Debug UI flags (DEBUG builds only)

The simulator has no Bluetooth, so a Debug build can be forced into any
page/state as it would look in regular use. Release builds ignore these
flags entirely (`DebugUIFlags` in
`ios/Sources/AsteroidOSSyncKit/DebugUIState.swift` returns `nil` outside
`#if DEBUG`, and no `CBCentralManager` is created when a state is forced,
so real Bluetooth state can never overwrite it).

Set a state and/or a sheet three ways (launch argument wins over
environment, which wins over UserDefaults):

| Flag | Launch argument | Environment | UserDefaults key |
| --- | --- | --- | --- |
| State | `--debug-ui=<state>` | `DEBUG_UI_STATE` | `debugUIState` |
| Page (sheet) | `--debug-page=<page>` | `DEBUG_UI_PAGE` | `debugUIPage` |

States (`--debug-ui`): `scan-empty` (searching, none found), `scan-found`
(fake discovered-watches list), `connecting` (detail screen; completes to
connected after ~8 s), `connected` (detail screen, 73 % battery,
screenshot/weather/watch-finder/bridge features available),
`disconnected` (detail screen; connect button reconnects),
`bluetooth-off`, `unauthorized`, `unsupported` (scan screen with the
matching message), `failed` (detail screen with a connection error).

Pages (`--debug-page`): `weather` (weather settings sheet), `ssh`
(watch-app SSH installer sheet). Combine with a state, e.g.
`connected` + `ssh`.

Interactions stay live as fakes: tapping scan searches then finds the
fake watches, tapping a watch (or the connect button) goes
connecting → connected, disconnect/unpair return to the disconnected /
scan screens, find-my-watch and time sync are no-ops, the screenshot
button simulates transfer progress, and manual weather sync is
acknowledged by the fake watch. Automatic weather sync is disabled
while a state is forced, so no real location/weather fetch fires. SSH
over BLE has no fake peer and errors immediately; SSH over Wi-Fi still
uses the real network path.

Examples:

```sh
# Defaults (persists across launches until deleted):
xcrun simctl spawn booted defaults write org.asteroidos.sync.ios \
  debugUIState -string connected
xcrun simctl spawn booted defaults write org.asteroidos.sync.ios \
  debugUIPage -string weather
xcrun simctl launch booted org.asteroidos.sync.ios
# Clear again:
xcrun simctl spawn booted defaults delete org.asteroidos.sync.ios debugUIState
xcrun simctl spawn booted defaults delete org.asteroidos.sync.ios debugUIPage

# One-off launch argument / environment:
xcrun simctl launch booted org.asteroidos.sync.ios --debug-ui=scan-found
SIMCTL_CHILD_DEBUG_UI_STATE=disconnected \
  xcrun simctl launch booted org.asteroidos.sync.ios
```

CI uses the defaults form to capture `main`, `scan-found`,
`detail-disconnected`, `detail-connected`, `weather` and `ssh` in light
and dark into the `simulator-screenshots` artifact.

## Primary Apple references

- [Core Bluetooth](https://developer.apple.com/documentation/corebluetooth)
- [Core Bluetooth background processing](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html)
- [AccessorySetupKit](https://developer.apple.com/documentation/accessorysetupkit)
- [Accessory Notifications](https://developer.apple.com/documentation/accessorynotifications)
- [Receiving iOS notifications on an accessory](https://developer.apple.com/documentation/AccessoryTransportExtension/receiving-ios-notifications-on-an-accessory)
- [MPRemoteCommandCenter](https://developer.apple.com/documentation/mediaplayer/mpremotecommandcenter)
- [Core Location authorization](https://developer.apple.com/documentation/CoreLocation/requesting-authorization-to-use-location-services)
- [AltStore Classic and PAL comparison](https://developer.altstore.io/)
- [AltStore Classic and AltServer](https://faq.altstore.io/altstore-classic/altserver)
- [Apple free Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account)
- [Apple alternative distribution and notarization](https://developer.apple.com/de/support/apps-in-the-eu/)

