# Native iOS companion

This is an unofficial, experimental iOS port of the Android AsteroidOS Sync companion app. It is community-made and is not affiliated with or endorsed by the AsteroidOS project or Apple Inc. The upstream Android project and this port are distributed under GPL-3.0; see the repository's [LICENSE](../LICENSE) and [AUTHORS](../AUTHORS).

The Xcode project follows the original scan screen and selected-watch detail flow, with watch scanning and selection, connection state, battery reporting, time sync, screenshot transfer and saving to Photos, and manual five-day weather sync using the watch's GATT format. The interface uses the original controls that have iOS equivalents; features that iOS cannot support are not presented as working controls. System navigation and controls use the current iOS appearance, with Liquid Glass on iOS 26 and later. The weather feature sends manually entered coordinates and the user's OpenWeather API key to OpenWeather's API; the key is stored in iOS Keychain. Bluetooth sync is directly between the iPhone and watch. This project does not operate an app backend.

This is a test build. It has not been validated on a physical iPhone and AsteroidOS watch. Build and device testing require Xcode on macOS and a physical iPhone/watch pair. The GitHub Actions workflow builds the Simulator app and an unsigned iPhone IPA on a hosted Mac. The IPA is not an Apple-approved marketplace or web-distribution package, and it cannot be installed by tapping its download. A tester may sign and sideload it with their own Apple Account through AltStore Classic/AltServer. Free-account signing has Apple limits and requires periodic refresh.

See [PORTING_REVIEW.md](PORTING_REVIEW.md) for the feature mapping and platform limitations.
