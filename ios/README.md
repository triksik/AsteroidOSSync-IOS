# Native iOS companion

This directory starts the native Swift port as a separate iOS codebase. The Android app remains in `../app`.

`AsteroidOSSync.xcodeproj` is the native iOS app target. It currently provides watch scanning and selection, connection state, battery reporting, automatic and manual time sync, screenshot transfer and saving to Photos, plus five-day weather sync using the watch's existing GATT format. Weather uses the user's OpenWeather API key, stored in iOS Keychain, and can request the current location. When configured, it syncs on watch connection, when the app returns to the foreground, and periodically while the app remains active. iOS may suspend the app in the background, so this is not a guaranteed background schedule.

AsteroidOS watches implement Apple's Notification Center Service (ANCS). After pairing the watch with the iPhone using a BLE scanner app such as nRF Connect, iOS can forward notifications directly to the watch; the companion app does not read or relay other apps' notifications. See the [AsteroidOS synchronization client notes](https://wiki.asteroidos.org/index.php/Synchronization_Clients).

SSH over BLE and installing `.ipk` watch applications are not available in the stock AsteroidOS BLE profiles. They require a new watch-side BLE service as well as iOS support; adding controls to this app alone would not make those features work.

GitHub Actions compiles the simulator app on a hosted Mac. BLE pairing, watch behavior, and installation on a physical iPhone still need device testing. Pushes do not package an IPA; the workflow only packages one after a manual run with `build_ipa` enabled.

The repository’s `iOS build` GitHub Actions workflow builds the simulator app and an unsigned iPhone IPA on a hosted Mac. For a physical test, the tester can install that IPA through AltStore Classic/AltServer using their own Apple Account; free-account provisioning requires periodic refresh.

## Distribution target: AltStore Classic (no paid developer account)

The no-fee path is AltStore Classic, not AltStore PAL. Classic does not require Apple notarization or a paid Apple Developer Program membership, but each user installs and signs the app with their own Apple Account through AltServer. With a free account, Apple limits sideloaded apps to three active apps per device and provisioning expires after seven days, so users need to refresh the app regularly from AltServer.

GitHub Actions can run the macOS/Xcode build and package an IPA for testing. It cannot test Bluetooth against the physical AsteroidOS watch; that still needs a real iPhone and watch. AltStore Classic supports distribution worldwide but offers fewer app entitlements than PAL, so any entitlement-dependent features must be checked before release.

See [PORTING_REVIEW.md](PORTING_REVIEW.md) for the complete feature mapping and platform constraints.

