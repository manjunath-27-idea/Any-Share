# Any-Share (Android)

**Offline-first, LAN-only encrypted chat and resumable large-file transfer for Android (Kotlin + Jetpack Compose).**

Any-Share has no cloud, no accounts, no telemetry, and no internet dependency. Two devices on the same network connect explicitly, pair with a 60-second six-digit OTP or QR (`peershare://pair?...`), and communicate directly over pinned TLS 1.3 using long-term EC P-256 device identities.

## Features

- **Explicit connect by default**: Connect via QR code, `peershare://pair?...` deep link, or `IP:port` + 6-digit OTP. LAN beacons and NSD mDNS (`_appshare._tcp`) stay off until **Visible on LAN** is enabled in Settings.
- **Persistent P-256 identity & pinned TLS 1.3**: Self-signed RFC 5280 X.509 v3 certificate with `DeviceID = SHA-256(SPKI)`, symmetric 6-digit SAS verification, and ECDSA-signed replay-protected API requests.
- **Multiline LAN chat & attachments**: Offline outbox queue with automatic retry and sync, inline image previews, and quarantine isolation for executable/script files (`.peershare-quarantine`).
- **Resumable chunked file transfers**: 1 MiB staged chunks with batched parallel workers and whole-file SHA-256 verification before atomic placement into the Downloads folder.
- **Per-chat opt-in command sandbox**: Off by default per contact; hermetic allow-list (`help`, `pwd`, `ls`, `cat`, `mkdir`, `rm`, `echo`, `sha256`, `date`, `whoami`) with automatic isolation on policy violations.

## Build

```bash
./gradlew assembleDebug
```

Debug APK output: `app/build/outputs/apk/debug/app-debug.apk`.
