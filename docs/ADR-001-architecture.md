# ADR-001 — Pragmatic LAN transport, UI framework and identity model

- **Status:** accepted (Phase 1)
- **Date:** 2026-12-11
- **Deciders:** PeerShare maintainers
- **Scope:** the pragmatic HTTPS/MVP track requested for Phase 1

## Context

PeerShare must work with **zero internet access** on Windows, macOS, Linux,
Android and iOS. It needs automatic LAN discovery, offline pairing, encrypted
chat, resumable large-file transfer, persistent device identity and strict
per-contact pinning. Human work is split across 5 platforms, and the first
release must be buildable and testable by a small team.

Two tracks were proposed:

1. **Pragmatic:** HTTPS (TLS 1.3) over TCP on port 53317, REST/JSON, mDNS +
   multicast discovery, Flutter UI, pure-Dart core.
2. **Hardened:** QUIC + SPAQE2 + BLAKE3, native transport, maximal performance
   and metadata resistance.

This ADR records the pragmatic track. The hardened track remains the planned
successor for the throughput and metadata goals the pragmatic track cannot meet.

## Decisions

### 1. Flutter UI with a shared pure-Dart core

**Decision:** Flutter for the five UIs; all protocol logic in
`packages/peershare_core`, a pure-Dart package with no Flutter dependency.

**Why:**

- One UI codebase and one language for all five targets; Android/iOS/desktop
  maturity is materially better than the alternatives available here.
- A pure-Dart core can be tested headlessly with `dart test` in the Dart VM —
  no emulator, no platform channel, no device farm. The end-to-end suite in
  this repository pairs real TCP/TLS sockets in-process.
- The core is reusable from a CLI (`tool/peershare_cli.dart`) and from CI.

**Alternatives rejected:**

| Option | Why not |
| --- | --- |
| Electron | ~100 MB runtime, weak mobile story, higher memory; three UI stacks still needed for mobile |
| Qt/C++ | Excellent native reach but heavy toolchain per target; slower iteration; harder to test headlessly here |
| React Native | Viable UI, but the networking/crypto core would be split across JS + native modules |
| Rust core + per-platform UI | Best long-term performance, but no Rust toolchain in this environment and 5 UI shells would multiply work |
| Kotlin Multiplatform | Strong Android/desktop, weaker iOS/Linux story for this team |

**Consequences:** The core is portable and testable, but performance is bounded
by `dart:io` and pure-Dart crypto (see “Throughput” below).

### 2. Embedded HTTPS on port 53317, not WebRTC

**Decision:** Every device runs the same embedded HTTPS server and uses the
same pinned HTTPS client. TLS 1.3, ECDSA P-256 certificates, REST/JSON.

**Why:**

- WebRTC brings ICE/STUN/TURN, SDP negotiation and a much larger dependency
  surface — all designed for NAT traversal over the internet, which is
  explicitly out of scope. On a LAN, direct TCP is simpler and deterministic.
- HTTPS gives a mature, auditable record layer with forward secrecy, AEAD and
  a certificate-derived identity. Pinning that identity is a few lines.
- A single request/response model makes chat, sync, transfer control and
  progress reporting uniform and easy to debug with standard tools.
- Symmetric client/server roles mean every device can initiate and receive,
  including simultaneous sends, without leader election.

**Alternatives rejected:**

| Option | Why not |
| --- | --- |
| WebRTC data channels | NAT traversal machinery we do not need; harder to test; opaque to Wireshark comparisons |
| Raw TCP + custom crypto | Rolling our own record layer is exactly what the spec forbids |
| QUIC | Better multiplexing and 0-RTT, but no mature pure-Dart implementation for all 5 targets; deferred to the hardened track |
| HTTP (plaintext) | Forbidden by the spec; no identity to pin |

**Consequences:** Head-of-line blocking per TCP connection; large transfers use
parallel requests to hide latency. Port conflicts are handled by trying up to
10 successive ports.

### 3. mDNS/DNS-SD plus low-frequency JSON beacons

**Decision:** Advertise `_appshare._tcp.local` over UDP 5353 and, in parallel,
send a compact JSON UDP beacon to `224.0.0.167:53318` (and to configured
seeds). Discovery is a hint only; TLS pinning is the authentication boundary.

**Why:**

- mDNS is the interoperable, OS-integrated standard and lets other DNS-SD
  browsers see the service.
- Some networks and adapters drop multicast or mDNS specifically; the JSON
  beacon is a second, independently parseable path using the same socket.
- Beacons carry only a random per-process instance ID, alias, port, bucket and
  a rotating HMAC tag — never the permanent DeviceID. Paired peers can
  correlate the tag; observers cannot.
- Manual IP entry and QR links cover client/VLAN isolation and hotspot setups.

**Consequences:** Multicast may be blocked on guest/enterprise Wi-Fi. The app
detects “no peers after 20 s”, surfaces the isolation hint, and offers manual
address entry. Two instances on one machine must use different discovery ports
(tests inject unicast seeds to avoid this).

### 4. Symmetric roles, no fixed client or server

**Decision:** Every peer runs the server and can act as a client. No device is
special.

**Why:** Users expect either side to start a chat or drop a file. Symmetry also
makes reconnect logic trivial: whichever side notices the other first can
re-drive queued work.

**Consequences:** Both sides must persist contacts and pins. Simultaneous
transfers are independent TCP connections and do not deadlock.

### 5. Keys in files with strict permissions; OS keystores deferred

**Decision:** Phase 1 stores the P-256 private key in
`<storage>/identity.json`, written atomically and `chmod 600` on POSIX. The
JSON store holds contacts, messages, transfer manifests and settings.

**Why:**

- Deterministic, debuggable, dependency-free and identical on all five targets.
- The private key is generated locally and never transmitted; certificates are
  regenerated only when the identity file is created.
- A device-local file is an acceptable MVP boundary for a LAN app with no
  account system.

**Alternatives rejected / deferred:**

- SQLCipher: heavier dependency, no benefit until message volume grows.
- Keychain/Keystore: platform-specific plugins and migration work; planned for
  Phase 2. `docs/SECURITY.md` documents the migration path
  (`flutter_secure_storage` or a platform channel) and the threat it addresses
  (another local user or malware reading the key).

**Consequences:** An attacker with read access to the app’s private directory
can impersonate the device. This is outside the Phase 1 threat model but is
called out explicitly.

### 6. Chunked transfer with per-chunk staging

**Decision:** A 1 MiB logical chunk size; each chunk is staged as its own file
inside the incoming transfer directory; a manifest of contiguous ranges is
persisted next to it; the final file is assembled sequentially, hashed with
SHA-256, and atomically renamed into Downloads only on a match.

**Why:** Dart has no portable “open existing file for positional writes”
mode (`FileMode.write`/`writeOnly` truncate, `append` ignores seeks). Per-chunk
files give crash-safe resume on every platform with no FFI, and assembly is
constant-memory.

**Consequences:** More small files during a transfer and one extra read/write
pass at assembly. Throughput is dominated by TLS and hashing, not staging.

### 7. Request signatures plus TLS body binding for bulk chunks

**Decision:** Control requests are signed over
`METHOD\nPATH\nTIMESTAMP\nNONCE\nSHA256(body)`. Chunk `PUT`s are signed over
the same canonical form but use the literal digest `tls`: TLS 1.3 AEAD already
guarantees body integrity, and hashing multi-megabyte bodies twice in pure Dart
halves throughput. The relaxation is accepted only on
`PUT /api/v1/transfers/...`, never on control routes.

**Why:** Keeps per-request sender authentication and replay protection while
removing a redundant O(file) CPU cost on both ends.

**Consequences:** The signature on a chunk request does not bind the chunk
bytes; it authorizes “write a chunk for this transfer at this offset”. An
attacker who could read the signature could alter the body — but the signature
only travels inside TLS, and nonces prevent replay. This is documented in
`docs/SECURITY.md`.

## Throughput reality check

The original acceptance criterion is 10 GB at >50 MB/s. On this Windows host:

- raw loopback TLS via `HttpServer.bindSecure` tops out at **~10–12 MiB/s**;
- pure-Dart SHA-256 runs at **~21 MiB/s**;
- the full stack achieves **2.4–5.2 MiB/s** for a 64 MiB file (machine-load
  dependent).

No amount of protocol tuning inside `dart:io` reaches 50 MiB/s here. The
selectable path to that number is the hardened track: native QUIC (or a Rust
core) and BLAKE3/native SHA-256, or at minimum platform-native hashing via FFI.
The pragmatic track therefore ships with an honest benchmark, a regression
guard, and a documented gap rather than a false claim.

## Follow-ups

1. Phase 2: drag-and-drop, contact management, custom ports, queue editing,
   per-transfer pause/resume, group transfers.
2. Phase 2: OS-keystore migration and SQLCipher for history at rest.
3. Phase 3: packaging/signing for all stores, optional Pro, and the hardened
   QUIC/BLAKE3 transport behind a feature flag.
