# AsteroidOS Sync iOS port review

This repository is currently an Android application. The iOS version should be a separate native Swift app under `ios/`, while the existing Android app remains buildable and available.

## Port progress

The first native iOS app slice is in place: foreground watch scanning and selection, saved-watch reconnect, battery notifications, time sync on connection/foreground/clock changes, screenshot transfer and Photos save, and five-day weather sync using the watch's existing characteristic encoding. Weather accepts the user's OpenWeather API key in Keychain and can use a one-shot current-location fix; configured weather sync runs on connection, foreground entry, and periodically while the app is active. iOS does not guarantee a repeating task while the app is suspended. The code has compiled on a hosted Mac, but BLE behavior has not been exercised against a physical watch.

## Feature mapping

| Android feature | iOS path | Feasibility and caveats |
| --- | --- | --- |
| Find and connect to AsteroidOS watch; remember selected watch | Core Bluetooth central, with AccessorySetupKit for a system guided picker where supported | Feasible. iOS owns the BLE connection lifecycle. Background BLE events can wake the app, but iOS does not allow an always-running service. Scanning and reconnect behavior need to be designed around suspension and state restoration. |
| Connection status and watch battery | Core Bluetooth service discovery and Battery Service notifications | Feasible. The app can show battery while connected and refresh after reconnect. |
| Clock and timezone sync | Send the existing six-byte time payload on connection, foreground, and significant clock/timezone changes | Feasible. iOS will not provide Android-style exact daily alarms while suspended, so periodic refresh must be best effort. |
| Weather, city, five-day forecast | Core Location plus an HTTPS forecast provider; reuse the current AsteroidOS weather characteristic encoding | Implemented with user-supplied OpenWeather API key stored in Keychain and one-shot current location. Automatic sync runs on watch connection, app foreground entry, and periodically while active. Background refresh is system controlled; no built-in provider key is copied from Android. |
| Watch screenshot download and save | Preserve the watch screenshot request/transfer protocol; receive over BLE and save through Photos APIs | Feasible, subject to iOS BLE payload/transfer limits and explicit Photos access. The current Android chunking/reassembly behavior needs to be ported and checked against the watch firmware. |
| Forward notifications from other apps | The watch implements Apple's Notification Center Service (ANCS) and receives iPhone notifications directly after BLE pairing | This does not require the iOS app to inspect Notification Center or relay notification contents. AsteroidOS documentation says iPhone users must pair through a BLE scanner/communication app such as nRF Connect because BLE-only watches do not appear in iOS Bluetooth Settings. Verify this pairing and notification flow on the target watch. The Android custom notification GATT profile is not the iPhone notification path. |
| SSH shell over BLE and install `.ipk` apps | New watch-side GATT transport/service plus iOS SSH client and package transfer/install flow | Not implemented by the existing AsteroidOS BLE profiles or the current iOS port. This is a coordinated watch firmware and iOS feature; a UI-only addition cannot provide a shell or run `opkg`. The watch service must be integrated into AsteroidOS for broad device coverage, with an initial installation/update path. |
| Incoming call notification | The watch can receive call alerts over its direct ANCS pairing, subject to what iOS forwards | This may display the notification, but does not give the app call audio, an incoming-call listener, or a supported way to answer a call from the watch. |
| Media title/artist, playback state, play/pause/skip, volume | No general system-wide iOS equivalent for a BLE companion app | Android reads other apps’ media sessions and can control them. iOS remote-command APIs are for the app that owns the active Now Playing session; they do not let this companion enumerate/control arbitrary players. A separate supported accessory audio control path or integrations with specific media apps would be needed. |
| Change iPhone ringer/silent mode when watch connects | No supported public API to read or change the iPhone’s hardware silent/ringer state | The Android feature that silences the phone and later restores its prior ringer mode cannot be ported. An in-app setting can only affect this app’s own behavior. |
| Per-app notification settings | Apple’s notification forwarding setup and settings UI | The current Android app list is based on installed Android packages. iOS does not expose a general installed-app inventory; the system selection UI is the appropriate replacement if accessory notification forwarding is available. |
| Find my watch | Implemented using the existing Notification Update characteristic | Sends the same replace-then-insert notification as Android. It makes the watch display/vibrate for the alert; it does not locate the watch or report its location. |
| Stay connected after reboot / automatic startup | Core Bluetooth background mode and state restoration | Partial. iOS can wake an app for certain Bluetooth events, but does not support Android’s persistent foreground service or unrestricted boot receiver. Reconnect and scheduled sync are best effort. |

## Requested feature status

- **iPhone notifications on the watch:** use AsteroidOS's built-in ANCS support. The tester pairs the watch to iPhone through a BLE scanner/communication app; the iOS companion does not need notification-reading access or a relay service.
- **Find my watch:** implemented through the stock notification GATT profile. The alert is not GPS tracking and does not provide a remote sounder.
- **Find my phone:** requires a watch-to-phone command. The existing Notification Feedback characteristic is explicitly undocumented and has no agreed command, so the iOS app cannot safely interpret it yet. Define a command in the watch daemon and expose it to this app before adding a control.
- **SSH over BLE and `.ipk` sideloading:** require a watch-side BLE-to-SSH transport and a secure package-install command, plus an iOS SSH client and installer. Bootstrap/update over the watch's existing USB or Wi-Fi SSH is approved. The service must be part of AsteroidOS or installed per watch image for broad coverage; it is not present in stock profiles.
- **Answer calls and call audio:** iOS does not expose a general API for a companion app to control the iPhone's cellular call state or tap another app's call audio. A watch could act as a Bluetooth Hands-Free Profile (HFP) accessory at the operating-system level, but that needs watch-side Bluetooth/audio integration and compatible hardware; BLE GATT alone cannot provide call audio.
- **Siri on the watch:** needs watch-side microphone/audio and a supported iPhone assistant trigger path. The current BLE sync protocol has none, and an iOS companion app cannot silently launch Siri or provide a general Siri remote-control API.

These items stay out of the iOS UI until their watch-side protocol or system-level support exists. The first engineering prerequisite for the remote features is a documented, versioned watch-side bridge protocol, followed by its per-device packaging and an initial USB/Wi-Fi SSH installer.

## Recommended delivery order

1. Establish a native Swift app and a shared protocol layer. Preserve the existing UUIDs and byte encodings.
2. Deliver a foreground connection flow with watch selection, connection state, battery, and time sync. Add Bluetooth state restoration after foreground behavior is stable.
3. Validate screenshot transfer and automatic weather sync on a real watch, including location permission and user API-key setup.
4. Verify the watch's built-in ANCS pairing and notification flow with an iPhone; document the BLE pairing requirement for testers.
5. Design and integrate a watch-side BLE SSH/package service before adding iOS shell or sideloading controls. Confirm it can ship across AsteroidOS device images and has a bootstrap update path.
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

