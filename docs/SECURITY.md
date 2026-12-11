# PeerShare security model and threat analysis

PeerShare is a LAN tool. It assumes the network is untrusted and hostile but
does **not** attempt to hide traffic patterns or protect against a compromised
local device. This document states what is defended, what is not, and why.

## 1. Assets

| Asset | Impact if compromised |
| --- | --- |
| Long-term P-256 private key | Full impersonation of the device; can decrypt nothing retroactively, but can sign as the device |
| Contact pins | Wrong pin = MITM; missing pin = silent redirection |
| Chat history | Confidentiality of past messages and file names |
| Files in transit and at rest | Confidentiality/integrity of user data |
| Pairing OTP | One-time ability to add a device, if captured inside the 60 s window |
| Discovery metadata | Alias, presence, approximate timing (no stable ID) |

## 2. Adversaries considered

1. **Passive LAN observer** — can capture all frames, including multicast and
   TLS records. Wireshark on the same switch/VLAN.
2. **Active on-path attacker** — can spoof ARP/DNS/mDNS, drop, replay or relay
   packets, and present its own certificates.
3. **Malicious nearby device** — can send beacons, connect to port 53317 and
   attempt pairing or signed requests.
4. **Malicious paired contact** — has a valid pin and can send messages and
   files. Treated as semi-trusted; can still attempt to exploit parsers.
5. **Local attacker with file access** — another user/malware reading the app
   data directory. Explicitly **out of scope for Phase 1** (see §6).

## 3. Defences

### 3.1 Transport

* TLS 1.3 is negotiated by BoringSSL for every connection; there is no HTTP
  listener and no plaintext fallback. A client that cannot establish TLS gets a
  connection error, not a downgrade.
* Cipher suites are the BoringSSL defaults for TLS 1.3 (AEAD only, PFS via
  ephemeral key exchange).
* Certificates are ephemeral in the TLS sense: the same long-term key signs a
  freshly generated certificate each start. Compromise of a TLS session key does
  not reveal the identity key or past traffic.

### 3.2 Identity and pinning

* `DeviceID = SHA-256(SPKI DER)`. The certificate is only a carrier; the pin is
  the key hash, so reissuing a certificate with the same key keeps the pin.
* The client uses `SecurityContext(withTrustedRoots: false)` and a
  `badCertificateCallback` that returns true **only** when the presented
  certificate's SPKI hash equals the expected contact DeviceID. Chain validation
  is intentionally bypassed because there is no CA in a LAN mesh.
* A wrong pin aborts before the request is sent, so a MITM cannot even observe
  the plaintext route or body.
* Contact keys are stored locally; forgetting a contact deletes the pin and the
  server immediately returns `403` for that DeviceID.

### 3.3 Pairing

* The OTP is displayed only on the receiving device (and optionally in the QR
  link). It is transmitted only inside TLS and compared in constant time.
* Codes are six digits, 60-second lifetime, single-use, regenerated on demand.
* Three wrong attempts trigger exponential lockout (30 s doubling, capped at
  15 min); pairing requests are also rate-limited to 8 per 60 s per source IP.
* After the OTP, both sides show a six-digit SAS derived from both pinned keys.
  A relay MITM must terminate two independent TLS sessions and therefore
  produces two different SAS values. Users compare the SAS out-of-band.
* Pairing verifies that the claimed `deviceId` is actually the hash of the
  supplied public key, preventing a client from registering a key it does not
  hold.

### 3.4 Request authentication and replay

Every control request carries a timestamp, a random nonce and an ECDSA signature
over method, path, timestamp, nonce and body SHA-256. The server enforces:

* ±120 s timestamp window;
* nonce uniqueness per sender for 5 minutes;
* signature verification against the stored contact key;
* sender must be trusted and not blocked.

An attacker who captures a request cannot replay it (nonce cache) or modify it
(body hash), and cannot forge a new one without the private key.

### 3.5 Bulk body binding trade-off

Chunk uploads sign the literal digest `tls` instead of hashing up to 4 MiB,
because TLS 1.3 AEAD already provides integrity and authenticity for every
record on the pinned session. The signature still binds the method, transfer id,
file id, timestamp and nonce. The relaxation is accepted only on the chunk-upload
route; every other request signs the body hash. See limitation L5.

### 3.6 Discovery privacy

Beacons and mDNS contain no permanent DeviceID. They carry:

* a random per-process instance id (changes every start),
* the user alias (optional stealth mode replaces it with "PeerShare device"),
* the HTTPS port,
* a rotating tag `HMAC-SHA256(deviceId, "peershare-eid-v1|bucket")[:24]` that
  changes every 10 minutes and can only be correlated by devices that already
  know the contact's DeviceID.

Passive observers therefore see changing random tags and cannot track a device
across sessions. They can still see presence, alias (unless stealth) and
traffic volume/timing.

### 3.7 Data at rest

Messages and manifests are stored locally as JSON/JSONL. The identity file is
written atomically and `chmod 600` on POSIX. This relies on OS account isolation
and app sandboxing.

## 4. Security non-goals (Phase 1)

* Hiding that PeerShare is running or that two devices are communicating.
* Protecting against a compromised OS, keylogger, or malware with the same user
  privileges.
* Remote command execution of any kind. Nothing in the codebase executes
  peer-supplied commands, paths or scripts. File names are sanitised.
* Anonymous/pseudonymous accounts, multi-user servers, or group key management.
* Certificate transparency, revocation lists or a PKI. Revocation is local
  (forget) and not propagated.

## 5. Known limitations

| # | Limitation | Impact | Mitigation / plan |
| --- | --- | --- | --- |
| L1 | Dart `SecurityContext` cannot force a minimum TLS version; the app relies on BoringSSL's default (TLS 1.2+ with 1.3 preferred). | A peer could theoretically negotiate <1.3 if a future BoringSSL default regresses. | Documented; verify negotiated version in a native build/Phase 2; pin BoringSSL defaults via a custom engine or native transport. |
| L2 | Private key and history are unencrypted on disk. | Local file read = impersonation + history disclosure. | OS sandbox + `chmod 600`; Phase 2 migration to Keychain/Keystore + SQLCipher (see §6). |
| L3 | Discovery alias is visible to the LAN unless stealth mode is on. | Presence/name leakage. | Stealth setting; rotating tags prevent long-term tracking. |
| L4 | A malicious paired contact can send arbitrarily many messages/files (no per-peer quota). | Disk/CPU exhaustion. | Body size caps, transfer file/size caps, UI limits; Phase 2 quotas. |
| L5 | The chunk signature covers transfer/file id, method, timestamp and nonce, but **not** `x-ps-offset` or `x-ps-chunk-count`; integrity of the bytes and the framing header is provided by TLS. | An on-path attacker who breaks TLS could rewrite a chunk's offset. TLS 1.3 AEAD makes this a non-issue without key compromise. | Include offset/count in the canonical string in protocol v2. |
| L6 | No replay protection for the unsigned `/hello` route. | Information disclosure only (public key/alias/port). | Acceptable; no secrets returned. |
| L7 | Clock skew > 120 s breaks signed requests. | Peers appear offline. | Documented; HLC timestamps are independent, but auth window uses wall clock. Phase 2 could use a skew-tolerant handshake. |
| L8 | Pure-Dart SHA-256 and `dart:io` TLS limit throughput (~4 MiB/s end-to-end here). | Large transfers are slow; 50 MB/s target unmet. | Native/QUIC + BLAKE3 track; see ADR. |

## 6. Key storage migration path (Phase 2)

1. Add `flutter_secure_storage` (Keychain on iOS/macOS, Keystore-backed
   EncryptedSharedPreferences on Android, DPAPI on Windows, libsecret on Linux)
   and store only the PKCS#8 private key there.
2. Keep the certificate/public key in the JSON store (they are public).
3. On first run after upgrade, read the legacy `identity.json`, import the key
   into the secure store, and overwrite the legacy field with a tombstone.
4. For history, introduce SQLCipher with the database key in the secure store;
   migrate JSONL once, keep a verified backup until the migration commits.

Threat addressed: another local user or commodity malware reading the app data
directory. Not addressed: malware running as the same user with memory access.

## 7. Verification recipes

### 7.1 Prove no plaintext on the wire

1. Start two nodes on the same host/LAN (CLI or app).
2. Pair, then send a chat message containing a unique marker
   (`PEERSHARE-CANARY-<random>`).
3. Capture on the loopback or Wi-Fi interface with Wireshark:
   `tcp.port == 53317 || udp.port == 53318 || udp.port == 5353`.
4. Apply **Follow TCP stream** and search for the marker and for the words
   `hello`, `Authorization`, and the message text. None may appear.
5. Confirm `tls.handshake.type == 1` (ClientHello) and that all application data
   records are encrypted (`tls.record.content_type == 23`, opaque payload).
6. Confirm the beacon (`udp.port == 53318`) contains only `v,i,a,p,t,b,ts` and
   **no** DeviceID or message text.

Automated equivalent: the e2e test “security: pinning, forged signatures,
replay and revocation” asserts that unsigned, tampered and replayed requests are
rejected, and that a wrong pin throws before data is sent.

### 7.2 Verify pinning

* Pair normally, then replace one side's `identity.json` with a fresh key (or
  point the client at a different server on the same port). The client must
  throw `ApiException` (“Peer did not present a pinned certificate”) and no
  request body may reach the server.
* The e2e test does this with a second `PeerShare` instance and a wrong
  `expectedDeviceId`.

### 7.3 Verify pairing throttle

* Send three wrong OTPs: the fourth attempt returns `429 locked` with
  `retryAfter`, and the lock duration doubles on subsequent failures.
* The e2e test “OTP lockout after three wrong attempts” asserts this.

## 8. Reporting

Security issues should be reported privately to the maintainers. Do not open a
public issue containing a working exploit against a deployed LAN.
