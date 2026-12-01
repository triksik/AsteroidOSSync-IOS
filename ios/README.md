# Native iOS companion

This directory starts the native Swift port as a separate iOS codebase. The Android app remains in `../app`.

`AsteroidOSSync.xcodeproj` is the native iOS app target. It currently provides watch scanning and selection, connection state, battery reporting, automatic and manual time sync, screenshot transfer and saving to Photos, plus manual five-day weather sync using the watch's existing GATT format. The weather feature asks for coordinates and an OpenWeather API key; the key is stored in iOS Keychain. `AsteroidOSSyncKit` contains the BLE protocol, Core Bluetooth client, and weather forecast encoder.

Build and device testing require Xcode on macOS and a physical iPhone/watch pair. This checkout is being prepared on Windows, so Xcode signing, simulator builds, and BLE hardware behavior cannot be validated here.

The repository’s `iOS build` GitHub Actions workflow builds the simulator app and an unsigned iPhone IPA on a hosted Mac. For a physical test, the tester can install that IPA through AltStore Classic/AltServer using their own Apple Account; free-account provisioning requires periodic refresh.

## Distribution target: AltStore Classic (no paid developer account)

The no-fee path is AltStore Classic, not AltStore PAL. Classic does not require Apple notarization or a paid Apple Developer Program membership, but each user installs and signs the app with their own Apple Account through AltServer. With a free account, Apple limits sideloaded apps to three active apps per device and provisioning expires after seven days, so users need to refresh the app regularly from AltServer.

GitHub Actions can run the macOS/Xcode build and package an IPA for testing. It cannot test Bluetooth against the physical AsteroidOS watch; that still needs a real iPhone and watch. AltStore Classic supports distribution worldwide but offers fewer app entitlements than PAL, so any entitlement-dependent features must be checked before release.

See [PORTING_REVIEW.md](PORTING_REVIEW.md) for the complete feature mapping and platform constraints.

