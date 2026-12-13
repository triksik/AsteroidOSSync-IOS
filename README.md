# AsteroidOS Sync — unofficial iOS port

This repository contains an independent, community-made iOS port of the AsteroidOS Sync companion app. It is not affiliated with, endorsed by, or an official release of the AsteroidOS project, Apple Inc., or OpenWeather.

The upstream project is the Android app [AsteroidOS/AsteroidOSSync](https://github.com/AsteroidOS/AsteroidOSSync). Its license is GPL-3.0-or-later. This iOS port is distributed under the same GPL-3.0-or-later terms; see [LICENSE](LICENSE) and [AUTHORS](AUTHORS). The complete corresponding source for the iOS app and its build workflow is available in [ios/](ios/) on this branch.

## Status

This is experimental software. The iOS app, watch daemon patch, and package installer have not been validated together on physical hardware. The automatic push build is simulator-only; this work has not produced or published an IPA. See [the port review](ios/PORTING_REVIEW.md) and [watch bridge setup notes](watch-bridge/README.md) for current limits.

## First test and feedback

Please begin with one physical iPhone and AsteroidOS watch before inviting a larger group. Test watch discovery and connection, battery display, manual time sync, screenshot transfer and Photos permission, then reconnect after closing and reopening the app. Weather sync is optional. By default it uses the iPhone's current location; coordinates (rounded to about 1 km) and your OpenWeather API key are sent to OpenWeather. Manual coordinates can be entered instead.

For a bug report, open [GitHub Issues](https://github.com/triksik/AsteroidOSSync-IOS/issues) and include the iPhone model and iOS version, watch model and AsteroidOS version, steps taken, expected result, and what happened. Remove personal details from screenshots and never include an API key. iOS background reconnect and exact scheduled sync are limited by the system; see the port review.

## Data

Bluetooth communication is directly between the iPhone and watch. The screenshot feature can save images received from the watch to the user's Photos library. If weather sync is used, coordinates — current location by default, or manually entered — rounded to about 1 km, and the OpenWeather API key are sent to OpenWeather's API to request a forecast; the key is stored locally in the iOS Keychain. This project does not operate a server for the app.

## License and names

The port and upstream code are provided under GPL-3.0-or-later; redistribution of the app binary must be accompanied by access to its corresponding source and license. The name AsteroidOS is used only to identify the compatible watch platform. All other product and company names belong to their respective owners.
