# Delivery phases

The specification defines three phases. This repository implements Phase 1 and
lays the groundwork for Phases 2–3. Remote command execution is a strict
non-goal in Phase 1 and is not present anywhere in the code.

## Phase 1 — core, shipped in this repository

**Goal:** two devices on one LAN can discover each other, pair offline, chat
securely and move large files with byte-exact resume.

Delivered:

- [x] Cross-platform Flutter shell (Windows, macOS, Linux, Android, iOS) with
      contacts, chat, transfers and settings.
- [x] Pure-Dart core (`packages/peershare_core`) shared by every platform.
- [x] mDNS/DNS-SD (`_appshare._tcp.local`) plus low-frequency JSON beacons;
      self-filtering; isolation detection.
- [x] Manual IP entry and QR/`peershare://` pairing as fallback.
- [x] Persistent P-256 identity, self-signed X.509 v3 certificate,
      `DeviceID = SHA-256(SPKI)`.
- [x] Offline six-digit OTP (60 s, single-use, throttled, lockout) and SAS
      verification.
- [x] Strict per-contact certificate pinning; no plaintext fallback.
- [x] Signed, replay-protected REST/JSON over TLS 1.3 on port 53317
      (configurable, auto port fallback).
- [x] Multiline chat, emoji, images, GIFs, arbitrary documents; local history.
- [x] Offline queueing and automatic reconnect across SSID/IP changes.
- [x] Two-step upload: `prepare` negotiation, 1 MiB logical chunks batched up to
      4 MiB, SHA-256 verification, atomic move to a configurable Downloads
      folder, resume from acknowledged ranges, parallel workers.
- [x] Contact revocation/forget; blocked devices rejected server-side.
- [x] Platform permissions/entitlements: Android manifest, iOS/macOS local
      network + multicast, Windows/Linux firewall guidance.
- [x] CLI (`tool/peershare_cli.dart`) and throughput benchmark
      (`tool/bench_transfer.dart`).
- [x] Automated tests: 12 unit + 8 end-to-end; Flutter analyze + widget tests.
- [x] Docs: ADR, protocol, security/threat model, platform matrix, user guide,
      acceptance tests, this phase plan; build/packaging scripts.

Explicit Phase 1 non-goals:

- Remote command execution of any kind.
- Internet relay, NAT traversal, accounts, cloud sync.
- Group chats or multi-peer transfers.
- Native/QUIC transport (performance target documented as unmet).
- OS keystore/SQLCipher (documented migration path).

## Phase 2 — polish and scale

Planned, not implemented here:

1. **Transfer UX**: drag-and-drop onto the window, transfer history browser,
   pause/resume per file, retry/cancel controls, queue editing, bandwidth cap.
2. **Contact management**: rename, pin/unpin, export/import contact list, bulk
   revoke, blocked list, per-contact notification settings.
3. **Custom ports and interface binding**: choose the HTTPS port and the
   discovery interface/group; support multiple NICs and VPNs explicitly.
4. **Group transfers**: send one file to several contacts with independent
   progress and resume; optional folder sending with preserved structure.
5. **Secure storage**: PKCS#8 key in Keychain/Keystore/DPAPI/libsecret; SQLCipher
   for history; verified one-time migration.
6. **Android foreground service**: keep sockets and transfers alive when
   backgrounded; notification with progress and cancel.
7. **Networking hardening**: include `x-ps-offset`/`x-ps-chunk-count` in the
   signature canonical string (protocol v2); optional TLS-version assertion via
   a native probe; IPv6-only network testing.
8. **Performance**: platform-native SHA-256 via FFI, larger batches, adaptive
   concurrency; re-measure and update the throughput guard.

## Phase 3 — ecosystem and distribution

Planned:

1. **Plugins**: a signed, versioned extension surface for things like sending a
   clipboard snippet, “open in app”, or custom file handlers. Plugins run in a
   restricted process with an explicit capability list.
2. **Packaging and signing**:
   - Windows: MSIX or Inno Setup, code signing, auto-update.
   - macOS: notarised `.dmg`, hardened runtime, App Store or direct.
   - Linux: AppImage, `.deb`, Flatpak manifest with network/multicast
     permissions.
   - Android: Play Store AAB, internal track; F-Droid build recipe.
   - iOS: App Store archive, TestFlight.
3. **Optional Pro**: larger teams, managed contact policies, audit export,
   priority support. Core LAN chat/transfer stays free and offline.
4. **Hardened transport track**: QUIC (or a Rust core) with SPAQE2 and BLAKE3,
   targeting the original 10 GB / >50 MB/s acceptance criterion, behind a
   feature flag and negotiated downgrade to TLS 1.3.
5. **Remote commands (optional, gated)**: if ever added, they must be
   - off by default and never part of Phase 1;
   - restricted to an explicit, signed allowlist of executables;
   - confirmed per invocation by the receiving user;
   - executed inside an OS sandbox with no ambient credentials;
   - fully audited locally.
   Until all five conditions are met, the feature does not ship.

## Milestones and gates

| Gate | Requirement |
| --- | --- |
| Phase 1 release | Core analyze/tests green; Flutter analyze/tests green; manual two-device checklist on at least Windows + Android; docs updated with measured throughput. |
| Phase 2 beta | Keystore/SQLCipher migration tested with an upgrade fixture; foreground-service soak test; resume across 20 forced kills. |
| Phase 3 stable | Signed/notarised artifacts on all five stores; hardened transport benchmark meets or explicitly re-baselines the target; plugin sandbox threat model reviewed. |
