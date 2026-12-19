# Watch-side bridge work

This folder contains the Find Phone watch app and an experimental SSH-over-BLE bridge patch.

## Find phone

The iOS client subscribes to AsteroidOS's existing Notification Feedback characteristic and turns the one-byte `0x01` event into a local notification. The watch-side daemon patch defines the matching `FindPhone` D-Bus method, and the launcher app `find-phone/` invokes it. Launching the watch app sends the event; it does not alter the stock AsteroidOS launcher or UI.

The daemon patches target AsteroidOS `asteroid-btsyncd` commit `e14fbcd9a157f0988204e874b03f6f800f89d645` and are apply-checked against it in CI (`.github/workflows/watch-bridge.yml`), but no AsteroidOS build has been run. The meta-asteroid bbappends apply them during package builds and install a D-Bus system-bus policy (`org.asteroidos.btsyncd.conf`) so the daemon can own its find-phone name; if that name cannot be owned, the daemon logs it and keeps running without find-phone.

### Build the watch packages

Use AsteroidOS's [build instructions](https://wiki.asteroidos.org/index.php/Building_AsteroidOS) and the codename for the watch being targeted. From the AsteroidOS source checkout, prepare its build directory:

```sh
. ./prepare-build.sh <watch-codename>
```

Add the absolute path to this repository's `watch-bridge/meta-asteroid` directory to `build/conf/bblayers.conf`, then build the patched daemon, launcher, and Find Phone app from the `build` directory:

```sh
bitbake asteroid-btsyncd asteroid-launcher asteroid-find-phone
```

The resulting `.ipk` files are placed under `build/tmp/deploy/ipk/<target-architecture>/`. Build and install them for the same watch image. This repository does not build, publish, or release watch packages.

The iPhone must have AsteroidOS Sync installed with notifications allowed when the watch app requests the phone finder; the alert is posted from app-level code so a background BLE wake can deliver it, but iOS may still suppress sound under Silent mode or Focus. Local alerts depend on the user's iOS notification permission.

## SSH bridge and app installation

The iOS client includes a pinned SSH client, a Wi-Fi bootstrap connection, and a confirmed `.ipk` upload/install path. The Wi-Fi route lets a tester install the bridge package using the watch's existing SSH access. The SSH fingerprint must be compared with the fingerprint from a trusted USB/Wi-Fi SSH session before approval. After installing the daemon package and restarting Bluetooth/the watch, reconnect in the app and use the BLE route. The same SSH host-key pin is used for Wi-Fi and BLE for that paired watch.

The watch patch adds a custom authenticated BLE GATT service and relays its byte stream to the watch's local SSH server. It is still experimental: the bbappend applies it during the package build, but no patched daemon package or image has been built and no hardware check has been done. The app installer runs a fixed opkg install command against the selected .ipk; use a package built for that watch image and an SSH account permitted to install packages. It does not sideload iOS IPA files.

## Notifications, calls, and Siri

AsteroidOS receives iPhone notifications through its native ANCS support; the iOS app does not read or relay other apps' notifications. Find Phone uses the custom feedback event described above.

An additional daemon and launcher patch exposes the positive and negative actions advertised by an iPhone's ANCS call notification as watch notification buttons. Choosing an action sends ANCS Perform Notification Action to iOS; Apple's specification says these actions may answer or decline an incoming call. The patch has not yet been built or checked on a device. [Apple ANCS specification](https://developer.apple.com/library/archive/documentation/CoreBluetooth/Reference/AppleNotificationCenterServiceSpecification/Specification/Specification.html)

This adds call control only. Audio on the watch still needs a working Bluetooth Hands-Free Profile route and watch microphone/speaker support. AsteroidOS defaults Bluetooth to BLE-only, so enabling classic Bluetooth and audio routing needs a device-image change and model-specific validation. Siri remains unimplemented; it needs the audio path plus a supported hands-free voice-assistant trigger. The Pixel Watch 2 (`aurora`) is a candidate for the first HFP/Siri feasibility study because AsteroidOS lists Bluetooth, microphone, and speaker as good on that model; this does not establish HFP or Siri support ([AsteroidOS feature list](https://asteroidos.org/watches/features/)).

## Compatibility

The patch and recipes need a successful OpenEmbedded image build and physical watch check. No specific watch model or AsteroidOS version has been validated, so broad compatibility cannot be claimed.