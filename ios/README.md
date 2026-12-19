# Native iOS companion

This directory starts the native Swift port as a separate iOS codebase. The Android app remains in `../app`.

`AsteroidOSSync.xcodeproj` is the native iOS app target (Xcode 26 or later required; deployment target iOS 16). To build to a device, select your own personal team in Signing & Capabilities — no team is committed. It currently provides watch scanning and selection, connection state, battery reporting, automatic and manual time sync, screenshot transfer and saving to Photos, find-my-watch, find-my-phone (with the watch-side patch), an SSH/.ipk installer (Wi-Fi bootstrap plus experimental BLE bridge), plus five-day weather sync using the watch's existing GATT format. Weather uses the user's OpenWeather API key, stored in iOS Keychain, and can request the current location. When configured, it syncs on watch connection, when the app returns to the foreground, and periodically while the app remains active. iOS may suspend the app in the background, so this is not a guaranteed background schedule.

AsteroidOS watches implement Apple's Notification Center Service (ANCS). After pairing the watch with the iPhone using a BLE scanner app such as nRF Connect, iOS can forward notifications directly to the watch; the companion app does not read or relay other apps' notifications. See the [AsteroidOS synchronization client notes](https://wiki.asteroidos.org/index.php/Synchronization_Clients).

SSH over BLE and installing `.ipk` watch applications are not available in the stock AsteroidOS BLE profiles. The experimental watch-side bridge patch and iOS client for them live in `../watch-bridge/` and this app, but they still need a watch-image build and hardware validation.

GitHub Actions runs the package unit tests and compiles the simulator app (Debug and Release) on a hosted Mac. BLE pairing, watch behavior, and installation on a physical iPhone still need device testing. Pushes do not package an IPA and none has been published; a manual workflow run with `build_ipa` enabled packages an unsigned Release IPA as a short-lived artifact. For a physical test, a tester can install that IPA through AltStore Classic/AltServer using their own Apple Account; free-account provisioning requires periodic refresh.

## Distribution target: AltStore Classic (no paid developer account)

The no-fee path is AltStore Classic, not AltStore PAL. Classic does not require Apple notarization or a paid Apple Developer Program membership, but each user installs and signs the app with their own Apple Account through AltServer. With a free account, Apple limits sideloaded apps to three active apps per device and provisioning expires after seven days, so users need to refresh the app regularly from AltServer.

GitHub Actions can run the macOS/Xcode build and package an IPA for testing. It cannot test Bluetooth against the physical AsteroidOS watch; that still needs a real iPhone and watch. AltStore Classic supports distribution worldwide but offers fewer app entitlements than PAL, so any entitlement-dependent features must be checked before release.

See [PORTING_REVIEW.md](PORTING_REVIEW.md) for the complete feature mapping and platform constraints.

