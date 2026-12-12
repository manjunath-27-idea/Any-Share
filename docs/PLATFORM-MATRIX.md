# Platform matrix

Status legend: **verified** = built/run on this repository's CI or the maintainer
machine; **analyzed** = static analysis and unit/widget tests pass but the
platform binary could not be produced here; **untested** = code path exists but
has not been executed.

| Platform | UI shell | Core engine | Connect model | Build tooling needed | Status |
| --- | --- | --- | --- | --- | --- |
| Windows 10/11 | Flutter desktop | pure Dart | QR/IP:port by default; mDNS + UDP opt-in | Visual Studio 2022 “Desktop development with C++” (MSVC v143, CMake, Windows 10/11 SDK), Flutter SDK | **verified** build + launch (manual two-device checklist pending) |
| macOS 12+ | Flutter desktop | pure Dart | QR/IP:port by default; mDNS + UDP opt-in | Xcode 15+, CocoaPods, Flutter SDK | **analyzed** (cannot build off-macOS) |
| Linux x64 | Flutter desktop | pure Dart | QR/IP:port by default; mDNS + UDP opt-in | clang, cmake, ninja, GTK 3 dev headers, `libsecret` optional, Flutter SDK | **analyzed** |
| Android 8+ (API 26+) | Flutter | pure Dart | QR/IP:port by default; mDNS + UDP opt-in | Android Studio / SDK 34+, JDK 17, Flutter SDK | **analyzed** (release build reaches R8; APK not produced on this 4 GB host) |
| iOS 13+ | Flutter | pure Dart | QR/IP:port by default; mDNS + UDP opt-in | macOS + Xcode 15+, CocoaPods | **untested** (requires macOS) |

The core logic is platform-independent Dart and is exercised in the Dart VM by
`dart test` (12 unit + 15 end-to-end tests). The Flutter shell passes
`flutter analyze` and its widget tests. Per-chat command execution is pure
Dart (`commands.dart`) and needs no platform-specific permission on any OS; it
never spawns a process.

## 1. Permissions and entitlements

### Android (`app/android/app/src/main/AndroidManifest.xml`)

| Permission | Why |
| --- | --- |
| `INTERNET` | opens the local HTTPS server and client sockets |
| `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE` | detect Wi-Fi/interface changes for reconnection |
| `CHANGE_WIFI_MULTICAST_STATE` | multicast lock, **only while “Visible on LAN” is on** |
| `NEARBY_WIFI_DEVICES` (API 33+, `neverForLocation`) | optional nearby-device discovery (opt-in) |
| `ACCESS_FINE_LOCATION` / `ACCESS_COARSE_LOCATION` (`maxSdkVersion=32`) | legacy Wi-Fi/multicast discovery (opt-in) |
| `POST_NOTIFICATIONS` | progress and new-message notifications |
| `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC` | keep transfers alive when backgrounded |
| `READ_EXTERNAL_STORAGE` (≤32), `READ_MEDIA_IMAGES` | pick images/GIFs to send |

`android:usesCleartextTraffic="false"` is set, so Android will not let the app
fall back to HTTP.

Runtime prompt to implement in Phase 2: multicast lock (`WifiManager`) and
foreground-service start; the manifest permissions are already declared. Android
13+ prompts for `NEARBY_WIFI_DEVICES`; users who deny it can still pair by QR or
manual address. With discovery off, none of the multicast/nearby permissions are
exercised.

### iOS (`app/ios/Runner/Info.plist`)

| Key | Value / why |
| --- | --- |
| `NSLocalNetworkUsageDescription` | required prompt text for LAN access |
| `NSBonjourServices` | `_appshare._tcp`, `_appshare._tcp.local` |
| `NSCameraUsageDescription` | QR scanning |
| `NSPhotoLibraryUsageDescription` | choosing photos/GIFs |

### macOS (`app/macos/Runner/*.entitlements` + `Info.plist`)

| Entitlement | Why |
| --- | --- |
| `com.apple.security.network.server` | accept inbound HTTPS |
| `com.apple.security.network.client` | call peers |
| `com.apple.security.files.user-selected.read-write` | attach picked files |
| `com.apple.security.files.downloads.read-write` | save received files |
| `com.apple.developer.networking.multicast` | mDNS + broadcast, only when visibility is on |

The multicast entitlement must be granted by Apple for distribution outside the
App Store, or the app must use manual/QR pairing on macOS 15+. Unsigned local
debug builds can usually use multicast without it.

### Windows

No manifest permission is needed, but the first inbound connection triggers
Windows Defender Firewall. Allow the app for **Private** networks only:

* Settings → Privacy & security → Windows Security → Firewall & network
  protection → Allow an app through firewall → add `peershare_app.exe` for
  Private.
* Or, from an elevated PowerShell:
  `New-NetFirewallRule -DisplayName "Any-Share" -Direction Inbound -Program "<path>\peershare_app.exe" -Profile Private -Action Allow -Protocol TCP -LocalPort 53317`
  and matching UDP rules for 53318/5353 only if you plan to use “Visible on LAN”.

### Linux

* Ensure the firewall allows TCP 53317 and UDP 53318/5353 on the local subnet.
  With `ufw`: `sudo ufw allow from 192.168.0.0/16 to any port 53317 proto tcp`,
  same for `53318/udp`.
* Some distros block multicast by default (`net.ipv4.icmp_echo_ignore_broadcasts`
  is unrelated; check `firewalld` zones). Manual address entry still works, and
  discovery is off unless you enable it.

## 2. Platform-specific notes

### Windows

* Build from a “x64 Native Tools Command Prompt for VS 2022”, or ensure
  `flutter doctor` reports the C++ workload.
* Long paths: keep the repository path short; CMake can fail with paths > 260
  chars.
* Windows Firewall may prompt separately for each new build output binary.

### macOS

* Sandboxed builds need the entitlements above; without
  `network.server` the listener fails with “Operation not permitted”.
* On macOS 15+, the multicast entitlement is required for mDNS; otherwise use
  `--no-mdns`/manual pairing.
* Notarisation and hardened runtime are Phase 3.

### Linux

* GTK 3 development headers are required: `sudo apt install libgtk-3-dev
  clang cmake ninja-build pkg-config`.
* `libsecret`/`gnome-keyring` is optional for Phase 2 secure storage.
* AppImage/Flatpak packaging is Phase 3; Flatpak needs network and multicast
  permissions in the manifest.

### Android

* The app runs a foreground service while a transfer is active; without it,
  Doze may suspend sockets. Implement the service in Phase 2 (manifest
  permissions are present).
* Some OEM ROMs (Xiaomi, Huawei) kill background sockets aggressively; keep the
  app in the foreground or disable battery optimisation for Any-Share.
* Android 13+ requires the nearby-devices permission; fall back to QR/manual if
  denied.
* `flutter build apk` needs the JDK 17 that Flutter is configured to use and NDK
  28.2; on a 4 GB host the R8 release-shrinking step needs other apps closed or
  a debug build (`flutter build apk --debug`).

### iOS

* iOS does not allow a persistent background listener; transfers pause when the
  app is backgrounded, and resume on foreground. This is normal for peer-to-peer
  apps and is documented to users.
* Local-network permission is mandatory on iOS 14+; the prompt appears on the
  first announcement or connection.
* Building requires macOS + Xcode; `ios/Runner` is generated and configured but
  unbuilt in this environment.

## 3. Build commands

```bash
# core
cd packages/peershare_core && dart pub get && dart analyze && dart test

# UI (choose one)
cd app
flutter pub get
flutter analyze
flutter test
flutter build windows --release
flutter build macos --release
flutter build linux --release
flutter build apk --release
flutter build ios --release --no-codesign   # macOS only
```

See `scripts/` for wrapper scripts and packaging notes.

## 4. Known platform gaps

1. No native code: hashing and TLS are pure Dart, so throughput is lower than a
   native implementation (see ADR §Throughput).
2. No background service implementation yet on Android; the manifest declares
   it, the Dart side does not start it.
3. No iOS background modes; transfers pause in background.
4. Secure storage/keystore integration is Phase 2.
5. macOS multicast entitlement requires an Apple-granted entitlement for
   distribution.
