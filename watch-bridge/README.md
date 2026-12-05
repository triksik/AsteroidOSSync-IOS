# Watch-side bridge work

This folder contains a first watch-side feature source slice and a draft SSH bridge contract.

## Find phone

The iOS client subscribes to AsteroidOS's existing Notification Feedback characteristic and turns the one-byte `0x01` event into a local notification. The watch-side daemon patch defines the matching `FindPhone` D-Bus method, and the launcher app `find-phone/` invokes it. Launching the watch app sends the event; it does not alter the stock AsteroidOS launcher or UI.

The daemon patch applies to AsteroidOS `asteroid-btsyncd` commit `e14fbcd9a157f0988204e874b03f6f800f89d645`. The included meta-asteroid bbappend adds the patch at build time. Add the `watch-bridge/meta-asteroid` directory as an OpenEmbedded layer and build `asteroid-btsyncd`. Build the QML app with the AsteroidOS Qt 6 SDK. The package recipe and tested `.ipk` artifacts are still pending; this repository currently contains source only.

The iPhone must have AsteroidOS Sync running and notifications allowed when the watch app requests the phone finder. Local alerts depend on the user's iOS notification permission.

## SSH bridge

See [PROTOCOL.md](PROTOCOL.md) for the versioned GATT/SSH/package design. The SSH daemon relay and iOS SSH client are not implemented yet; the reserved GATT UUIDs should not be advertised until both ends are ready.

## Compatibility

A repository branch is not an AsteroidOS watch image. The daemon patch and app package must be built and checked for each supported AsteroidOS release/device image before claiming compatibility.