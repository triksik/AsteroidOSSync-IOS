# Watch-side bridge work

This folder contains a first watch-side feature source slice and a draft SSH bridge contract.

## Find phone

The iOS client subscribes to AsteroidOS's existing Notification Feedback characteristic and turns the one-byte `0x01` event into a local notification. The watch-side daemon patch defines the matching `FindPhone` D-Bus method, and the launcher app `find-phone/` invokes it. Launching the watch app sends the event; it does not alter the stock AsteroidOS launcher or UI.

The daemon patch applies to AsteroidOS `asteroid-btsyncd` commit `e14fbcd9a157f0988204e874b03f6f800f89d645`. The included meta-asteroid bbappend adds the patch at build time. Add the `watch-bridge/meta-asteroid` directory as an OpenEmbedded layer and build `asteroid-btsyncd` and `asteroid-find-phone`. The app recipe produces a device-specific `.ipk`; no package is built or released from this repo yet.

The iPhone must have AsteroidOS Sync running and notifications allowed when the watch app requests the phone finder. Local alerts depend on the user's iOS notification permission.

## SSH bridge and app installation

The iOS client now discovers the reserved GATT service and exposes a bounded byte-stream transport (`sendBridgeData` and `bridgeDataReceived`). This is only transport plumbing. The watch-side SSH daemon relay, an SSH client with host-key verification, bootstrap flow, and the confirmed `.ipk` upload/install path are still unfinished. Do not treat these as available features or install packages from this draft. See [PROTOCOL.md](PROTOCOL.md) for the intended contract.

## Compatibility

The OpenEmbedded recipes build for the selected watch image, but each AsteroidOS release/device image still needs a build and hardware check before compatibility can be claimed.