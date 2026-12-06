# Watch-side bridge work

This folder contains the Find Phone watch app and an experimental SSH-over-BLE bridge patch.

## Find phone

The iOS client subscribes to AsteroidOS's existing Notification Feedback characteristic and turns the one-byte `0x01` event into a local notification. The watch-side daemon patch defines the matching `FindPhone` D-Bus method, and the launcher app `find-phone/` invokes it. Launching the watch app sends the event; it does not alter the stock AsteroidOS launcher or UI.

The patch targets AsteroidOS `asteroid-btsyncd` commit `e14fbcd9a157f0988204e874b03f6f800f89d645`; it has not yet been applied or built against that source. The included meta-asteroid bbappend adds it at build time. Add `watch-bridge/meta-asteroid` as an OpenEmbedded layer and build `asteroid-btsyncd` and `asteroid-find-phone` for one selected watch image. The app recipe produces a device-specific `.ipk`; this repository does not currently build or release that package.

The iPhone must have AsteroidOS Sync running and notifications allowed when the watch app requests the phone finder. Local alerts depend on the user's iOS notification permission.

## SSH bridge and app installation

The iOS client includes a pinned SSH client, a Wi-Fi bootstrap connection, and a confirmed `.ipk` upload/install path. The Wi-Fi route lets a tester install the bridge package using the watch's existing SSH access. The SSH fingerprint must be compared with the fingerprint from a trusted USB/Wi-Fi SSH session before approval. After installing the daemon package and restarting Bluetooth/the watch, reconnect in the app and use the BLE route. The same SSH host-key pin is used for Wi-Fi and BLE for that paired watch.

The watch patch adds a custom authenticated BLE GATT service and relays its byte stream to the watch's local SSH server. It is still an experimental patch: it has not been applied to the pinned upstream daemon source, built into an image, or checked on hardware. The app installer runs a fixed opkg install command against the selected .ipk; use a package built for that watch image and an SSH account permitted to install packages. It does not sideload iOS IPA files.

## Notifications, calls, and Siri

AsteroidOS can receive iPhone notifications through its native ANCS support when the watch is paired/configured for it; the iOS app does not read other apps' notifications and cannot relay them itself. Find Phone is separate and is supported through the custom feedback event described above.

Call audio and answering depend on watch-side Bluetooth call/audio profiles and model support; this bridge does not add those profiles. Siri is an iOS system assistant and cannot be launched as a watch-side AsteroidOS feature through the public iOS app APIs. These capabilities are not implemented in this port.

## Compatibility

The patch and recipes need a successful OpenEmbedded image build and physical watch check. No specific watch model or AsteroidOS version has been validated, so broad compatibility cannot be claimed.