# Any-Share

**Offline-first, LAN-only chat and resumable large-file transfer for Windows,
macOS, Linux, Android and iOS.**

Any-Share has no cloud, no accounts, no telemetry and no internet dependency.
Two devices on the same network connect explicitly, pair with a six-digit
offline code or QR, and then talk directly over pinned TLS 1.3. Files resume
byte-exactly after a crash, Wi-Fi change or app restart.

```
┌──────────────────────────── Flutter UI (5 platforms) ────────────────────────────┐
│  contacts · chat · transfers · settings · QR pairing · per-chat commands          │
└───────────────────────────────────────┬───────────────────────────────────────────┘
                                        │  ChangeNotifier / streams
┌───────────────────────────────────────▼───────────────────────────────────────────┐
│                       packages/peershare_core  (pure Dart)                        │
│  identity & X.509 · explicit connect · pairing · signed REST · transfers · store  │
└───────┬───────────────────┬────────────────────┬───────────────────┬──────────────┘
        │                   │                    │                   │
   QR / IP:port      optional "Visible      HTTPS server :53317    pinned HTTPS
  (always works)      on LAN" (off)         TLS 1.3 + P-256         client
```

![Any-Share running on Windows 11](docs/screenshots/any-share-windows.png)

*Any-Share on Windows 11 — dark theme, LAN visibility off by default.*

> **Name note:** the app is **Any-Share**. The Dart packages and protocol
> identifiers keep the original `peershare` name (`packages/peershare_core`,
> `peershare://pair?...`, `peershare_app.exe`) so existing pinned devices and
> deep links keep working.

## Two apps in this repository

The project ships two independent implementations of the same protocol:

| Path | Stack | Targets | Status |
| --- | --- | --- | --- |
| `app/` + `packages/peershare_core/` | Flutter / Dart | Windows, macOS, Linux, Android, iOS | Windows release built and verified (screenshot above) |
| `android-kotlin/` | Kotlin + Jetpack Compose | Android | Debug APK builds (`assembleDebug`) |

Because both speak the same pinned TLS 1.3 protocol and `peershare://pair?...`
links, a Flutter desktop and the Kotlin Android app can pair with each other.

### Kotlin Android app (`android-kotlin/`)

A native Android port for devices where a Flutter runtime is not wanted.

```bash
cd android-kotlin
./gradlew assembleDebug          # Android Studio / Flutter SDK not required
# APK: app/build/outputs/apk/debug/app-debug.apk
```

It needs `JAVA_HOME` (JDK 17) and `local.properties` with `sdk.dir=...`. The
debug keystore and `local.properties` stay local and are git-ignored. See
[`android-kotlin/README.md`](android-kotlin/README.md) for its feature list.

### Flutter app (`app/`)

Builds all five platforms from one codebase; see *Build and run* below.

## What works today (Phase 1)

- **Explicit connect by default**: QR / `peershare://pair?...` or the host's
  `IP:port` plus a six-digit OTP. The app sends no multicast, broadcast or mDNS
  traffic until the user turns on **Visible on LAN** in Settings.
- **Optional visibility**: when enabled, mDNS/DNS-SD (`_appshare._tcp.local`)
  and a low-frequency JSON beacon let nearby devices appear automatically.
  Self-announcements are filtered and random per-process IDs prevent trivial
  tracking. Turn it off and the sockets close immediately.
- **Offline pairing** with a 60-second six-digit OTP (`?pin=`) and/or QR /
  `peershare://pair?...` deep link. Pairing happens *inside* TLS; after the OTP
  both sides display a six-digit SAS derived from both pinned keys.
- **Persistent device identity**: EC P-256 long-term keypair, custom
  self-signed X.509 v3 certificate, `DeviceID = SHA-256(SPKI)`. Private keys
  never leave the device.
- **Strict per-contact pinning**: the client refuses any certificate whose
  SPKI hash is not the expected DeviceID. No plaintext fallback.
- **Signed, replay-protected requests**: every route except `/hello` and
  `/pair/request` carries an ECDSA signature over method, path, timestamp,
  nonce and (for control calls) the SHA-256 body hash. ±120 s clock window and
  a nonce cache. `/hello` is identity-free; the client derives the peer's
  DeviceID from the certificate it just verified.
- **Multiline chat** with emoji, images, GIFs, documents and arbitrary files.
  Messages are persisted locally, queued while offline and flushed when the
  peer reappears.
- **Resumable chunked transfer** with prepare/manifest, 1 MiB logical chunks,
  crash-safe per-chunk staging, SHA-256 whole-file verification before an
  atomic move into the Downloads folder, and parallel workers. Executables and
  scripts are routed to a quarantine folder instead of Downloads.
- **Returning sessions** use the last-known endpoint and pinned identity, so a
  restart reconnects without scanning the LAN. If the peer's IP changed, enter
  the new `IP:port` once; the pin is unchanged.
- **Per-chat, opt-in commands**: each chat has its own off-by-default toggle
  for a fixed allow-list of sandboxed commands. There is no shell, no OS
  process and no remote terminal; path escapes, shell syntax and risky files
  isolate the chat and disable commands until a human re-enables them.
- **Revocation**: forgetting a contact deletes the pin, history and command
  sandbox, and the server immediately rejects further requests from that
  DeviceID.

Remote shell/terminal access remains a **strict non-goal**. The command feature
is a deliberately small, hermetic interpreter, not a general remote-execution
channel.

## Repository layout

```
packages/peershare_core/    Pure-Dart protocol engine + tests + CLI + benchmark
  lib/src/identity.dart     keypair persistence, signatures, OTP
  lib/src/x509.dart         minimal RFC 5280 v3 cert generator, DeviceID, SAS
  lib/src/discovery.dart    optional beacons, rotating tags, manual peers, QR
  lib/src/mdns.dart         optional DNS-SD responder for _appshare._tcp.local
  lib/src/commands.dart     hermetic, allow-listed per-chat command sandbox
  lib/src/file_safety.dart  risky-file classifier for quarantine/isolation
  lib/src/pairing.dart      OTP lifetime, attempts, exponential lockout
  lib/src/server.dart       embedded HTTPS API, auth middleware, routes
  lib/src/transport.dart    pinned HTTPS client
  lib/src/transfer.dart     prepare/chunk/resume/verify pipeline
  lib/src/store.dart        atomic JSON/JSONL persistence
  lib/src/peer_share.dart   facade wiring everything together
  tool/peershare_cli.dart   headless CLI for two-machine acceptance tests
  tool/bench_transfer.dart  end-to-end throughput benchmark
app/                        Flutter shell for Windows/macOS/Linux/Android/iOS
android-kotlin/             Native Kotlin + Compose Android port of the same protocol
docs/                       ADR, protocol, security, platform matrix, guides
scripts/                    build & packaging scripts per platform
```

## Quick start

### Run the core test-suite

```bash
cd packages/peershare_core
dart pub get
dart analyze          # clean
dart test             # 12 unit + 15 end-to-end tests
```

Or run everything (core + Flutter shell) with:

```powershell
pwsh scripts/verify.ps1        # Windows
./scripts/verify.sh            # macOS/Linux
```

### Two-process acceptance smoke test

```powershell
pwsh scripts/acceptance.ps1    # pairs, chats and transfers a 4 MiB file over loopback
./scripts/acceptance.sh
```

### Run the app (desktop)

```bash
cd app
flutter pub get
flutter run -d windows    # or macos / linux
```

> The Windows desktop build needs the Visual Studio **Desktop development with
> C++** workload (MSVC, CMake, Windows 10 SDK). With that workload installed,
> `flutter build windows --release` links and the app launches here; the
> two-device manual checklist is still pending. See `docs/PLATFORM-MATRIX.md`.

### Run two headless nodes on one machine (acceptance testing)

```bash
# terminal 1
dart run tool/peershare_cli.dart serve --dir /tmp/ps-a --alias Alice --port 53317

# terminal 2
dart run tool/peershare_cli.dart serve --dir /tmp/ps-b --alias Bob --port 53327

# terminal 2: pair using the OTP printed by terminal 1
dart run tool/peershare_cli.dart pair --dir /tmp/ps-b \
  --host 127.0.0.1 --port 53317 --otp <code>

# then chat or send a file
dart run tool/peershare_cli.dart text --dir /tmp/ps-b --peer <AliceDeviceId> --text "hello"
dart run tool/peershare_cli.dart file --dir /tmp/ps-b --peer <AliceDeviceId> --path ./big.bin
```

### Benchmark

```bash
dart run tool/bench_transfer.dart 256
```

## Measured performance (this Windows host, loopback)

| Path | Result |
| --- | --- |
| Raw `dart:io` TLS to a loopback `HttpServer` | **10–12 MiB/s** |
| Raw TCP loopback | **~86 MiB/s** |
| Pure-Dart SHA-256 (`package:crypto` / pointycastle) | **~21–22 MiB/s** |
| Any-Share end-to-end, 64 MiB file, 4 workers, 4 MiB batched requests | **2.4–5.2 MiB/s** (machine-load dependent) |

The 50 MiB/s acceptance target from the specification is **not met by the
pragmatic Dart track on this machine**. The bottleneck is the Dart
`dart:io`/BoringSSL TLS transport (~10–12 MiB/s here) plus hashing the file
twice in pure Dart; the protocol framing, parallelism and resume logic are not
the limit. The hardened Phase-2/3 track (native QUIC or a Rust core with
BLAKE3/native SHA) is the path to the original target. This is recorded
honestly in `docs/ACCEPTANCE-TESTS.md` and the ADR rather than papered over.

## Security summary

- TLS 1.3 with PFS is negotiated by BoringSSL; Dart's `SecurityContext` cannot
  force a minimum version, so the app documents this instead of pretending.
- The server certificate is the identity. Pinning compares the expected
  DeviceID against `SHA-256(SPKI)` of the presented certificate.
- OTPs are single-use, 60-second, throttled per IP and locked with exponential
  backoff after three failures.
- The SAS is symmetric: `SHA-256("peershare-sas-v1|" + sorted(deviceA, deviceB))`
  truncated to six digits.
- Bulk chunk bodies rely on TLS 1.3 AEAD for integrity rather than a second
  pure-Dart SHA-256; the request signature still binds method, path, timestamp
  and nonce. Control requests always sign the body hash.
- **Per-chat commands are opt-in and hermetic.** A chat must be explicitly
  enabled; commands run in a private folder with a fixed allow-list, never
  through a shell or OS process. Absolute paths, `..`, symlink escapes, shell
  metacharacters and executable/script files are refused. A violation disables
  commands and isolates that chat until the user reviews it.
- Received files with executable/script extensions or executable headers are
  stored in `.peershare-quarantine` and are never auto-opened or executed.

See `docs/SECURITY.md` for the threat model and residual risks.

## Documentation

- [`docs/ADR-001-architecture.md`](docs/ADR-001-architecture.md)
- [`docs/PROTOCOL.md`](docs/PROTOCOL.md)
- [`docs/SECURITY.md`](docs/SECURITY.md)
- [`docs/PLATFORM-MATRIX.md`](docs/PLATFORM-MATRIX.md)
- [`docs/USER-GUIDE.md`](docs/USER-GUIDE.md)
- [`docs/ACCEPTANCE-TESTS.md`](docs/ACCEPTANCE-TESTS.md)
- [`docs/PHASES.md`](docs/PHASES.md)

## License

MIT. Cryptographic primitives are provided by `basic_utils` / `pointycastle`;
the certificate encoder is implemented locally to produce DER that BoringSSL
accepts.
