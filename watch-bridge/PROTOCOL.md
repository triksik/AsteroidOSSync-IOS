# AsteroidOS Sync watch bridge protocol

Status: draft for the first watch-side implementation.

The bridge extends the existing AsteroidOS BLE connection. It does not replace the stock notification, weather, battery, screenshot, or time services. The phone exposes the BLE SSH/package route only after the watch reports this service. It may show Wi-Fi bootstrap controls while the watch is connected over Bluetooth but this service is absent.

## BLE service

Use the AsteroidOS custom UUID base:

- Bridge Service: `0000A571-0000-0000-0000-00A57E401D05`
- Phone-to-watch stream (write with response): `0000A501-0000-0000-0000-00A57E401D05`
- Watch-to-phone stream (indicate): `0000A502-0000-0000-0000-00A57E401D05`

The SSH stream characteristics require authenticated encryption at the BLE link layer. Find-phone events use the existing AsteroidOS Notification Feedback characteristic (`00009002-0000-0000-0000-00A57E401D05`). GATT writes and indications carry opaque bytes. Each GATT value is one consecutive segment of its direction's byte stream; the client and server must reassemble values in order. Phone-to-watch writes use write-with-response. The watch submits one outbound value every 10 ms to limit the queued indications; ATT confirmations provide link-level delivery. This is a pacing measure rather than a per-chunk application acknowledgement, and the timing still needs device testing. The watch opens the local SSH socket on the first phone-to-watch write after the phone subscribes to the indication characteristic. It resets that socket when the subscription ends and after 30 seconds without phone writes or socket reads; the iOS client resets the subscription before each BLE SSH attempt and sends a keepalive command every 20 seconds while connected.

The SSH protocol itself provides user authentication, confidentiality, integrity, host identity, and terminal/package commands. The bridge must forward the stream only to the watch's loopback SSH server on port 22; it must not expose arbitrary TCP forwarding.

## Find-phone event

The watch sends one byte, `0x01`, through the Notification Feedback characteristic when the user asks to find the phone. The iPhone emits a local alert only after the user grants notification permission. Unknown event values are ignored.

## Package installation

The iPhone selects a local `.ipk`, uploads it to a fixed temporary path through the authenticated SSH session, and requests `opkg install` for that path. The app must show the package name and request explicit confirmation before installation. It must not execute arbitrary commands supplied by the package or from a text field.

## Bootstrap and compatibility

The BLE bridge is not in stock AsteroidOS images. The first bridge package is installed and updated over the watch's existing USB or Wi-Fi SSH service. The iPhone must hide BLE SSH controls when the service is absent, while allowing the Wi-Fi bootstrap route so the user can install the bridge package. Package builds and tested compatibility are tracked per AsteroidOS release/device image; a shared protocol UUID does not guarantee every watch image contains the bridge.

## Calls and Siri

AsteroidOS receives iPhone notifications through native ANCS. The watch-side call-action patch requests the positive and negative action labels when iOS advertises them, displays those actions on the incoming-call notification, and sends the selected ANCS Perform Notification Action command. Apple says these actions may answer or decline the call. This is separate from the SSH GATT bridge and does not depend on the iOS app reading Phone.app state.

Call audio still needs a working watch-side Bluetooth Hands-Free Profile, microphone, speaker, controller firmware, and audio routing. Siri needs that audio path plus a supported hands-free voice-assistant trigger. Neither call audio nor Siri is implemented by this GATT bridge.
