# AsteroidOS Sync watch bridge protocol

Status: draft for the first watch-side implementation.

The bridge extends the existing AsteroidOS BLE connection. It does not replace the stock notification, weather, battery, screenshot, or time services. The phone must only expose SSH/package controls after the watch reports this service.

## BLE service

Use the AsteroidOS custom UUID base:

- Bridge Service: `0000A571-0000-0000-0000-00A57E401D05`
- Phone-to-watch stream (write with response): `0000A501-0000-0000-0000-00A57E401D05`
- Watch-to-phone stream (notify): `0000A502-0000-0000-0000-00A57E401D05`
- Watch events (indicate): `0000A503-0000-0000-0000-00A57E401D05`

All characteristics require authenticated encryption at the BLE link layer. GATT writes and notifications carry opaque bytes. Each GATT value is one consecutive segment of its direction's byte stream; the client and server must reassemble writes/notifications in order. Write-with-response provides backpressure. A session is closed when the BLE connection drops.

The SSH protocol itself provides user authentication, confidentiality, integrity, host identity, and terminal/package commands. The bridge must forward the stream only to the watch's loopback SSH server on port 22; it must not expose arbitrary TCP forwarding.

## Event messages

The Watch Events characteristic sends one UTF-8 line per event:

- `ASTEROID-SYNC/1 FIND_PHONE` — the watch asks the phone to emit a find-phone alert.

Unknown or malformed lines are ignored. Events never contain notification content, credentials, or shell commands.

## Package installation

The iPhone selects a local `.ipk`, uploads it to a fixed temporary path through the authenticated SSH session, and requests `opkg install` for that path. The app must show the package name and request explicit confirmation before installation. It must not execute arbitrary commands supplied by the package or from a text field.

## Bootstrap and compatibility

The BLE bridge is not in stock AsteroidOS images. The first bridge package is installed and updated over the watch's existing USB or Wi-Fi SSH service. The iPhone must hide bridge controls when the service is absent. Package builds and tested compatibility are tracked per AsteroidOS release/device image; a shared protocol UUID does not guarantee every watch image contains the bridge.

## Call audio and Siri

Call audio and Siri are separate from this GATT bridge. They need a watch-side Bluetooth Hands-Free Profile implementation and working microphone, speaker, controller firmware, and audio routing. The iOS app does not receive cellular call audio or control Apple's Phone call state through this service.
