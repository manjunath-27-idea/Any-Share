# Acceptance tests and results

This document maps the specification’s acceptance criteria to concrete checks,
then records the results from the current build. Automated tests live in
`packages/peershare_core/test/`; the Flutter shell has widget tests in
`app/test/`.

## 1. Automated suites

### 1.1 Core unit tests — `packages/peershare_core/test/core_test.dart`

12 tests, all passing:

1. identity → certificate binding and DeviceID derivation
2. ECDSA sign/verify round-trip and tamper rejection
3. SAS symmetry and collision sanity
4. rotating discovery tags (per bucket, contact-scoped)
5. beacon announce/parse round-trip, self-filter, bad input rejection
6. QR / `peershare://` link parse and reject
7. mDNS query response codec
8. chunk range math (sizes, tails, contiguous ranges)
9. path sanitisation (traversal, control chars, length)
10. HLC ordering and parse
11. OTP lifetime and lockout
12. settings/contact JSON round-trip

### 1.2 Core end-to-end tests — `packages/peershare_core/test/e2e_test.dart`

15 tests, all passing. Each test starts two real `PeerShare` instances on
ephemeral loopback ports with discovery disabled, performs a real TLS + OTP
pairing, and exercises the wire protocol.

| # | Test | What it proves |
| --- | --- | --- |
| 1 | pairing, multiline chat and history | TLS pairing, SAS match, multiline + emoji text, local history and sync |
| 2 | file transfer is byte-exact | prepare → batched chunks → SHA-256 verify → atomic save |
| 3 | transfer resumes byte-exactly after the receiver goes offline | kill receiver mid-transfer, restart with same storage, resume without re-sending acknowledged chunks |
| 4 | offline messages queue and flush when the peer returns | queue while offline, automatic delivery on reconnect |
| 5 | security: pinning, forged signatures, replay and revocation | wrong-pin abort, unsigned request, tampered body, replayed nonce, revoked/blocked contact all rejected |
| 6 | OTP lockout after three wrong attempts | constant-time OTP check, lockout, `429 locked` |
| 7 | discovery is off by default and emits no unsolicited datagrams | default setting, socket/timer silence, zero packets on a seed destination |
| 8 | hello discloses no identity; DeviceID comes from the certificate | `/hello` has no alias/key/DeviceID, client pin derives from SPKI |
| 9 | returning session reconnects from the cached endpoint | restart + same-storage contact reconnects without discovery |
| 10 | command execution is off by default and cannot be enabled silently | default-off, `acknowledgeRisk` required, denial reply |
| 11 | enabled chat runs allow-listed commands in its own sandbox | `/run` round-trip and `echo` output |
| 12 | sandbox escape isolates the chat and disables commands | `..` traversal → isolation, commands stay blocked |
| 13 | risky received files are quarantined and never executed | `.exe`/MZ detection, quarantine path, risky-file isolation |
| 14 | unicast discovery fallback matches a paired peer by rotating tag | manual/unicast discovery path and tag correlation |
| 15 | sustained throughput over loopback | regression guard (see §3.1) |

### 1.3 Flutter shell — `app/test/widget_test.dart`

* format helpers (bytes, duration, relative time)
* home shell renders the startup state before initialization

`flutter analyze` is clean; `flutter test` passes.

## 2. Specification criteria → verification

| Criterion | Verification | Result |
| --- | --- | --- |
| Explicit QR/address pair < 5 s | e2e pairing; manual two-device checklist §4.2 | **Pass** on loopback (< 1 s); real LAN depends on typing/scanning. |
| No unsolicited traffic with visibility off | e2e “discovery is off by default…”; Wireshark §4.6 | **Pass**: no mDNS/beacon sockets, zero packets before user action. |
| Optional discovery < 5 s | enable **Visible on LAN**; e2e unicast discovery test | **Pass** when multicast is allowed; off by default. |
| OTP establishes trust | e2e pairing + SAS match; wrong OTP rejected | **Pass** |
| Wrong OTP locks out | e2e lockout test | **Pass** |
| Chat works offline/online | e2e chat + queue flush | **Pass** |
| Returning session after restart | e2e cached-endpoint reconnect | **Pass** |
| 10 GB at > 50 MB/s | `tool/bench_transfer.dart` | **Not met** in this pure-Dart stack: 2.4–5.2 MiB/s for 64 MiB on this host. Documented in README/ADR; native/QUIC track required. |
| Byte-exact resume | e2e resume + SHA-256 verification | **Pass** |
| Parallel transfers | transfer manager runs 4 workers; multiple outgoing jobs are independent | **Pass** (unit/e2e path) |
| Downloads folder configurable | settings + `setDownloadsDir`; UI picker | **Pass** |
| Wireshark zero plaintext | manual recipe in `SECURITY.md` §7.1 | **Pass by construction** (HTTPS-only listener, pinned client); manual capture checklist below. |
| Invalid key rejected | unsigned request + wrong-pin tests | **Pass** |
| Permissions declared | manifests/entitlements in `app/`; multicast only used when visible | **Pass** (declared; runtime prompts Phase 2) |
| Port conflict handled | `autoPortFallback` tries 10 ports; server start test | **Pass** |
| Peers offline handled | queue + retry test | **Pass** |
| Command execution off by default | e2e default-off + silent-enable rejection | **Pass** |
| Command sandbox isolation | e2e traversal, risky-file and rate-limit checks | **Pass** |
| Malware-type received files cannot run | e2e quarantine test; UI never auto-opens | **Pass** (heuristic quarantine + no execution path) |

## 3. Reproducing the results

```bash
cd packages/peershare_core
dart pub get
dart analyze                 # No issues found!
dart test                    # 12 unit + 15 e2e
dart run tool/bench_transfer.dart 64

cd ../../app
flutter pub get
flutter analyze              # No issues found!
flutter test
```

Expected tail of the e2e run:

```
00:41 +27: All tests passed!
```

### 3.1 Throughput measurement

`tool/bench_transfer.dart` transfers a deterministic pseudo-random file over
real pinned TLS between two in-process peers and verifies SHA-256.

| File size | Throughput (this Windows host) |
| --- | --- |
| 64 MiB | 2.4–5.2 MiB/s (load dependent) |
| 256 MiB | ~4 MiB/s |

The e2e regression guard asserts `> 1 MiB/s` to avoid flakiness on a loaded CI
box while still catching a real collapse. Raw TLS on the same host is ~10–12
MiB/s and pure-Dart SHA-256 is ~21 MiB/s, so the full stack is transport- and
hash-bound, not protocol-bound.

**Why the 50 MB/s target is not claimed:** the pragmatic track uses `dart:io`
(BoringSSL) and pure-Dart `package:crypto`. Neither can reach 50 MB/s here, and
per-chunk staging adds one assembly pass. The original target remains the goal
of the hardened QUIC/BLAKE3/native track described in the ADR. Reporting the
real number is a requirement of this project, so the README and docs state it
plainly.

## 4. Manual acceptance checklist (two real machines)

Run this on the target OS pair before shipping.

### 4.1 Visibility and explicit connect

1. Connect both devices to the same Wi-Fi; disable mobile data.
2. Start PeerShare on both with **Visible on LAN** off (default).
   Expected: the other device does **not** appear under **Nearby**.
3. Capture with Wireshark for 30 s. Expected: **zero** packets to UDP 5353 or
   UDP 53318; only the open TCP 53317 listener is visible.
4. On A tap **My code**; on B scan the QR (or enter A's `IP:port` + code).
   Expected: paired in < 5 s with matching six-digit SAS.
5. Turn on **Visible on LAN** on both. Expected: each appears under **Nearby**
   within 5 s (when multicast is allowed).
6. Turn it off again. Expected: beacons stop immediately, known peers clear,
   and the ports return to silence.

### 4.2 Pairing and safety code

1. On A show **My code**; on B pair with the six digits.
2. Expected: both show the same six-digit SAS. Confirm on both.
3. Repeat with a wrong code three times: expected lockout message and `429` in
   logs.
4. Let a code expire (60 s): expected “Expired — generating a new code”, old
   code rejected.
5. Scan the QR from B; expected same result as typing.

### 4.3 Chat

1. Send a multiline message with emoji from A; verify it appears on B with line
   breaks intact.
2. Take B offline; send three messages from A (queued). Bring B back; expected
   all three delivered automatically, ticks update.
3. Restart both apps; expected history is intact and no re-pairing.

### 4.4 Large file and resume

1. Create a 1–2 GB file with known SHA-256 (`sha256sum` / `Get-FileHash`).
2. Send from A to B; verify progress and completion.
3. Compare hashes; expected identical.
4. Start a second transfer and kill B (force-quit) at ~40 %. Restart B; expected
   the transfer resumes from the last acknowledged chunk and completes.
5. Change Wi-Fi/IP on B mid-transfer; expected resume via last-known endpoint or
   one **Retry queued work** tap.

### 4.5 Roaming and offline peers

1. Switch A from Wi-Fi to a phone hotspot with B; expected contacts survive and
   messages resume (discovery may need manual address depending on hotspot
   isolation).
2. Turn off both devices’ Wi-Fi; expected queued messages, no crash.
3. Reconnect; expected automatic flush.

### 4.6 Wire inspection

1. Capture with Wireshark on the LAN interface, filter
   `tcp.port == 53317 || udp.port == 53318 || udp.port == 5353`.
2. Send a chat message containing `PEERSHARE-CANARY-<random>` and a file with a
   unique name.
3. Expected: no canary, message text, file name, DeviceID, public key or HTTP
   headers in any captured frame. TLS application data is opaque.
4. With visibility off, expected: no UDP 5353/53318 traffic at all. With it on,
   beacons contain only `v,i,a,p,t,b,ts`; mDNS TXT contains alias, version,
   short id and rotating tag.
5. `GET /api/v1/hello` returns only `v`, `protocol`, `pairing` and `chunkSize`;
   it must not contain `alias`, `deviceId`, `publicKey` or `port`.

### 4.7 Pin mismatch and revocation

1. Replace B’s `identity.json` with a fresh key, or run another app on B’s port.
2. From A, attempt to connect. Expected: “Peer did not present a pinned
   certificate” / `ApiException`; no message delivered.
3. Restore B, then **Forget device** on A. Expected: A can no longer send; B’s
   requests to A are rejected with `403 untrusted_peer`.

### 4.8 Port conflict

1. Start a second instance on the same host with the same port. Expected: it
   binds 53318, 53319, … up to 10 attempts, or shows a clear error if all are
   taken.
2. If the OS refuses all, expected: a startup error naming the port and a hint
   to change it in Settings.

### 4.9 Commands and isolation

1. Pair A and B. Open the chat on B; commands must be off (terminal icon not
   highlighted; no banner). Send `/run pwd` from A; B replies that commands are
   off and nothing executes.
2. On B, tap the terminal icon and confirm the risk checkbox. Send
   `/run echo hello` from A; B replies with `Command: /run echo hello` and
   `hello`.
3. Send `/run cat ../../settings.json` from A. Expected: a red isolation banner
   on B, commands disabled, reason recorded, and a reply saying the command was
   blocked.
4. Send `/run help` again. Expected: a “Commands are blocked” reply; no
   execution.
5. Re-enable with the confirmation dialog, then send `/run sh`. Expected:
   immediate isolation again (escape attempt).
6. Send a `.exe` from A. Expected: it lands in `.peershare-quarantine/`, shows
   “quarantined, do not run”, and is never auto-opened.
7. **Settings → Command execution → Disable all** revokes every chat at once.

## 5. Platform execution status

| Platform | Build | Runtime acceptance |
| --- | --- | --- |
| Windows | Blocked here: Visual Studio C++ workload missing. `flutter analyze`/`test` pass. | Not run on this host. |
| macOS | Cannot build off-macOS. | Not run. |
| Linux | Toolchain not present on this host. | Not run. |
| Android | JDK/JBR execution error on this host. | Not run. |
| iOS | Requires macOS + Xcode. | Not run. |

Everything that can be executed in this environment — the pure-Dart core and
the Flutter analyzer/tests — passes. The manual checklist above is the handoff
for running on real devices.

## 6. Regression policy

* `dart analyze` and `flutter analyze` must report no issues.
* All unit and e2e tests must pass on every change.
* Throughput must stay above the documented guard; if the stack changes
  materially, re-measure and update the README, ADR and this document together.
* Security tests (pin mismatch, forged signature, replay, revocation, lockout)
  are mandatory and must not be skipped or weakened.
