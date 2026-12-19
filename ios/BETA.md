# First beta checklist (0.3.0, build 3)

## What CI proves
- Swift package unit tests pass; Debug and Release simulator builds compile.
- 12 simulator screenshots (scan, disconnected, connected, weather, SSH; light/dark) render cleanly, Liquid Glass on iOS 26.
- Manual `build_ipa` workflow run packages an unsigned Release IPA (`asteroid-ios-build` artifact, 7-day retention).

## What CI cannot prove — hardware blockers
1. Physical iPhone + AsteroidOS watch: discovery, pairing, reconnect after app kill/reboot.
2. Battery readout, manual/automatic time sync.
3. Screenshot transfer + Photos permission flow.
4. Weather sync with a real OpenWeather key (GPS and manual coordinates).
5. Find-my-watch; find-my-phone, SSH/.ipk only after watch-bridge image build.
6. ANCS notification forwarding and call actions after pairing.

## Distribution decision
- **AltStore Classic (chosen default):** unsigned IPA, tester signs with own Apple Account via AltServer. Free account: 7-day provisioning refresh, max 3 sideloaded apps. No paid account, no review.
- **TestFlight:** needs paid Apple Developer Program ($99/yr), signing certificates, App Store Connect app record, beta review. Smoother installs/updates, but a real commitment and public-ish listing metadata.
- Do not publish an IPA publicly until at least checklist items 1–3 pass on real hardware.

## Beta feedback to request
iPhone model + iOS version, watch model + AsteroidOS version, exact steps, expected vs actual, screenshots with personal details removed. Never API keys or SSH passwords.
