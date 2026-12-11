# PeerShare Protocol (v1)

This document is the implementation contract for `packages/peershare_core`.
It describes what goes on the wire; it is deliberately independent of the
Flutter UI.

## 1. Roles and ports

Every installation is both a server and a client. There is no leader, broker or
cloud component.

| Purpose | Transport | Default port |
| --- | --- | --- |
| Embedded HTTPS API | TCP + TLS 1.3, ECDSA P-256 | **53317** (configurable, tries +1…+9 if busy) |
| JSON discovery beacon (opt-in) | UDP multicast/broadcast | **53318** |
| mDNS/DNS-SD, `_appshare._tcp.local` (opt-in) | UDP multicast | **5353** (standard) |

Discovery is **off by default**: until the user turns on **Visible on LAN**,
PeerShare opens none of the UDP sockets above and sends no unsolicited traffic.
The HTTPS listener is always open so already-paired devices can reconnect.

All API payloads are JSON (`content-type: application/json`). Chunk uploads are
`application/octet-stream`. There is **no HTTP listener** and no redirect from
HTTP: a plaintext request fails at the TLS layer.

## 2. Identity

On first launch the device generates an EC P-256 keypair and a self-signed
X.509 v3 certificate (SANs `peershare.local`, `localhost`, and local IPs; 10-year
validity). The certificate is regenerated from the key each start and never
needs a CA.

```
DeviceID = lowercase hex SHA-256( SubjectPublicKeyInfo DER )
```

* The DeviceID is the only stable name. Aliases are cosmetic and mutable.
* The private key never leaves the device and is never placed in a request.
* All connections are authenticated by *pinning*: the client computes
  `SHA-256(SPKI)` from the presented certificate and requires it to equal the
  expected contact DeviceID. A mismatch aborts the connection before any byte of
  the request is written.

The identity is persisted in `<storage>/identity.json`; the public key is also
stored in each contact record so signatures can be verified offline.

## 3. Connecting

Trust always comes from TLS pinning. There are two ways to find the address;
only the second one is automatic.

### 3.0 Explicit connect (default)

1. The host shows its `IP:port` and a 60-second OTP, or a QR / deep link that
   contains both.
2. The guest connects directly, verifies the certificate pin on first use, and
   sends the OTP inside TLS.
3. Returned sessions reuse the contact's cached `lastHost`/`lastPort`. If the
   address changed, the user enters the new `IP:port` once; the pin is
   unchanged.

No mDNS, multicast, broadcast or BLE traffic is involved in this path.

### 3.1 mDNS (opt-in)

Only active while **Visible on LAN** is on.

The service instance is named `PeerShare-<hex>._appshare._tcp.local`, with a
target host `peershare-<hex>.local`. The responder answers PTR/SRV/TXT/A/AAAA
queries and publishes TTL 120 s. The TXT record carries `alias`, `v=1`,
`device` (short id) and `tag`.

### 3.2 JSON beacon (opt-in)

Only active while **Visible on LAN** is on. Sent to `224.0.0.167:53318` (IPv4)
and `ff02::1`/configured seeds every second, and immediately on opt-in. Shape:

```json
{
  "v": 1,
  "i": "9f3c1a2b7d4e6f80",
  "a": "Alice's laptop",
  "p": 53317,
  "t": "6c1d0e9a7b2f...24 hex chars",
  "b": 2957461,
  "ts": 1796985600000
}
```

* `i` — random per-process instance ID, regenerated on every start.
* `t` — rotating contact-scoped tag:
  `HMAC-SHA256(deviceId, "peershare-eid-v1|<bucket>")[:24 hex]`.
* `b` — 10-minute time bucket. Receivers accept `b-1 … b+1` to tolerate clock
  skew.
* No permanent DeviceID and no owner identity are in the beacon. Only devices
  that already know a contact's DeviceID can recognise its tag.

Self-announcements are dropped by comparing `i` and by checking the tag against
the local DeviceID. A peer disappears after 30 s without a beacon.

If no peer is seen for 20 s while discovery is enabled, the service reports
`isolationSuspected = true` so the UI can suggest a hotspot or manual address.
If multicast binding fails entirely, status becomes `multicast unavailable` and
the UI falls back to unicast seeds/manual entry.

### 3.3 Pairing links

```
peershare://pair?host=192.168.1.42&port=53317&otp=123456&alias=Alice
```

`otp` must be six digits. The link is only useful while the displayed code is
valid (60 s) and single-use.

## 4. Pairing

Pairing is a two-message exchange performed **inside TLS**. The client has not
yet pinned the server, so it performs a *first-use* connection: it computes the
certificate's DeviceID, uses the `/pair/request` response to confirm the server
holds the matching key, and then pins it. The OTP proves physical presence; the
SAS proves no relay.

### 4.1 Flow

1. **Server displays** a six-digit OTP (`/hello` exposes only
   `pairing: true`; the code itself is only shown on the device or in the QR
   link).
2. **Client → `POST /api/v1/pair/request`** (unsigned, inside TLS):

```json
{
  "otp": "123456",
  "deviceId": "<client DeviceID>",
  "alias": "Bob",
  "publicKey": "-----BEGIN PUBLIC KEY-----\n...",
  "port": 53317
}
```

`port` lets the responder remember how to reach the initiator later without
discovery.

3. **Server verifies** the OTP (constant-time), that `deviceId` equals
   `SHA-256(SPKI(publicKey))`, that it is not self-pairing, and that pairing is
   not locked. On success it stores the client as a trusted contact and returns:

```json
{
  "ok": true,
  "deviceId": "<server DeviceID>",
  "alias": "Alice",
  "publicKey": "-----BEGIN PUBLIC KEY-----\n...",
  "sas": "482913",
  "port": 53317
}
```

4. **Client stores** the server contact, then both sides display the same
   **SAS**:

```
SAS = decimal( SHA-256("peershare-sas-v1|" + min(idA,idB) + "|" + max(idA,idB))[0..4] mod 1e6 )
```

The SAS is a function of both pinned keys only. A MITM that terminates two TLS
sessions produces two different SAS values, which users detect by comparing
out-of-band.

### 4.2 Failure handling

| Condition | Response |
| --- | --- |
| wrong OTP | `401 {"error":"otp_invalid"}` |
| > 8 attempts / 60 s from one IP | `429 {"error":"rate_limited"}` |
| 3 wrong OTPs | lockout starts at 30 s, doubles per extra failure (max 15 min) |
| `deviceId` ≠ hash of key | `401 {"error":"key_mismatch"}` |
| malformed key | `401 {"error":"invalid_key"}` |
| pairing with self | `401 {"error":"self_pair"}` |

A new OTP is generated every 60 s and on demand. Successful pairing consumes the
code; it cannot be replayed.

## 5. Signed requests

Every route except `GET /api/v1/hello` and `POST /api/v1/pair/request` requires a
signature. Requests are rejected unless the sender is a stored, trusted,
non-blocked contact.

### 5.1 Headers

| Header | Value |
| --- | --- |
| `x-ps-device` | sender DeviceID |
| `x-ps-timestamp` | Unix epoch milliseconds |
| `x-ps-nonce` | 16–128 chars, base64url or hex, unique per request |
| `x-ps-signature` | base64 ECDSA P-256 signature (DER) |
| `x-ps-body-binding` | optional `tls` (bulk chunks only, see below) |

### 5.2 Canonical string

```
METHOD \n
PATH_WITH_QUERY \n
TIMESTAMP \n
NONCE \n
BODY_DIGEST
```

`BODY_DIGEST` is lowercase hex SHA-256 of the exact request body, except when the
request is a chunk `PUT` carrying `x-ps-body-binding: tls`, in which case the
literal string `tls` is used.

The signature is `ECDSA-P256-SHA256(canonical)` encoded as base64 DER.

### 5.3 Validation order

1. All five headers present; timestamp parses.
2. `|now - timestamp| ≤ 120 000 ms`.
3. Sender is a known trusted contact.
4. Signature verifies against the contact's stored public key.
5. Nonce has not been seen from this sender in the last 5 minutes (cache is
   pruned on each request).
6. Route-specific checks (peer id, transfer ids, sizes).

Any failure → `401 {"error":"unauthorized"}`; unknown/blocked contact →
`403 {"error":"untrusted_peer"}`.

### 5.4 Why bulk chunks use `tls` binding

TLS 1.3 AEAD already authenticates every record and ties it to the session, so a
second whole-body SHA-256 costs a full pass over the data on both ends (>100 ms
per 4 MiB in pure Dart) without adding protection on a pinned connection. The
relaxation is accepted **only** for `PUT /api/v1/transfers/{id}/files/{fileId}`;
all control requests still sign the body hash. The signature still binds the
method, transfer/file ids, offset (`x-ps-offset`), timestamp and nonce, so a
captured signature cannot be retargeted to another transfer or offset (the
offset is not currently in the canonical string — see SECURITY.md, known
limitation L5).

## 6. Endpoints

| Method | Path | Auth | Purpose |
| --- | --- | --- | --- |
| GET | `/api/v1/hello` | none | protocol version, pairing flag, chunk size (no identity) |
| POST | `/api/v1/pair/request` | OTP | pairing |
| POST | `/api/v1/messages` | signed | deliver one chat message |
| POST | `/api/v1/sync` | signed | fetch messages after a cursor |
| POST | `/api/v1/transfers/prepare` | signed | announce a transfer / negotiate resume |
| PUT | `/api/v1/transfers/{tid}/files/{fid}` | signed | upload one batch of chunks |
| POST | `/api/v1/transfers/{tid}/files/{fid}/complete` | signed | verify + finalise a file |
| GET | `/api/v1/transfers/{tid}/status` | signed | per-file received ranges |
| POST | `/api/v1/transfers/{tid}/cancel` | signed | abort an incoming transfer |

### 6.1 `GET /hello`

```json
{
  "v": 1,
  "protocol": 1,
  "pairing": true,
  "chunkSize": 1048576
}
```

Used only to confirm reachability. It is unsigned and deliberately
identity-free: the peer's DeviceID is `SHA-256(SPKI)` of the certificate on the
TLS connection the client just verified. It carries no alias, public key, port
or stable identifier.

### 6.2 `POST /messages`

```json
{
  "message": {
    "id": "uuid",
    "peerId": "<sender DeviceID>",
    "direction": "incoming",
    "kind": "text",
    "text": "hello\nmultiline",
    "hlc": "1796985600000|0|<sender>",
    "createdAt": 1796985600000,
    "status": "queued",
    "attachment": null
  }
}
```

The server forces `direction = incoming` and rejects `peerId != authenticated
sender`. Attachments reference a `transferId`, `fileId`, `fileName`, `size` and
`sha256` so the receiver can correlate the chat bubble with the transfer.

### 6.3 `POST /sync`

Request: `{"since": "<HLC string or null>"}`.

Response:

```json
{
  "messages": [ … ],
  "serverTime": 1796985600123
}
```

The receiver flips `direction` to `incoming` and advances its cursor. Sync is
idempotent by message id; duplicates are ignored by the store.

## 7. Transfer protocol

Logical chunk size is **1 MiB**. The sender coalesces up to four adjacent chunks
into one request (max 4 MiB body), which amortises ECDSA sign/verify and HTTP
overhead while keeping 1 MiB resume granularity. Concurrency defaults to 4
workers, configurable in Settings.

### 7.1 `prepare`

```json
{
  "transferId": "uuid",
  "files": [
    {
      "fileId": "uuid",
      "name": "movie.mkv",
      "relPath": "movies/movie.mkv",
      "size": 10737418240,
      "sha256": "hex…"
    }
  ]
}
```

The receiver validates ids (`[A-Za-z0-9_-]{8,64}`), size (≥ 0, ≤ 1 TB), and
SHA-256 format, then creates an incoming job and returns the set of already
received chunk ranges per file:

```json
{
  "ok": true,
  "transferId": "uuid",
  "chunkSize": 1048576,
  "files": {
    "<fileId>": {"received": [[0, 42], [90, 120]], "size": 10737418240}
  }
}
```

Re-sending `prepare` for an existing transfer must repeat the same `fileId`,
`size` and `sha256`; otherwise the receiver answers `409 transfer_conflict`.
This is the resume negotiation: the sender simply skips acknowledged ranges.

### 7.2 `PUT` chunk batch

Headers: `x-ps-offset: <byte offset of first chunk>`,
`x-ps-chunk-count: <n>` (present only when > 1), plus the signed-request
headers with `x-ps-body-binding: tls`.

Body: concatenated chunk bytes, `min(4 MiB, remaining)`. Each logical chunk is
written to its own staging file, so a crash at any point leaves a resumable set
of complete chunks.

Response: `{"ok": true, "received": <new total bytes>, "nextOffset": <int>}`.

### 7.3 `complete`

`POST /api/v1/transfers/{tid}/files/{fid}/complete` with `{}`.

The receiver:

1. checks every chunk is present,
2. assembles them sequentially into a temporary file,
3. computes SHA-256 over the assembled bytes,
4. compares to the manifest,
5. atomically renames into the Downloads folder (sanitised name, collision
   suffixing),
6. marks the job complete, emits an event and a chat attachment.

Response: `{"ok": true, "path": "…", "sha256": "…"}`. On mismatch:
`409 {"error":"hash_mismatch"}` and the staging data is retained for retry.

### 7.4 `status` and `cancel`

`GET /status` returns `{"ok":true,"status":"transferring","files":{…ranges…}}`.
`POST /cancel` marks the job cancelled and deletes staging files.

### 7.5 Downloads

Files land in the configured Downloads folder (default
`<app support>/peershare/Downloads`, or the platform Downloads directory plus
`PeerShare`). Names are sanitised against traversal and control characters,
truncated to 180 chars preserving the extension, and de-duplicated with ` (n)`.

Before the atomic move, the receiver classifies the file. Executable/script
extensions, macro-enabled documents, and executable magic bytes (MZ, ELF,
Mach-O, shebang) are written to
`<Downloads>/.peershare-quarantine/<transferId>/` instead, marked
`quarantined: true` with a `quarantineReason`, and never auto-opened. This is a
heuristic safety net, not an antivirus.

### 7.6 Commands (per-chat, allow-listed)

Commands are not a separate endpoint. They travel as ordinary signed chat
messages whose text begins with `/run `:

```
/run echo hello
/run ls
/run cat notes.txt
```

The receiving side executes the command only if that contact's local
`commandsEnabled` flag is true and the contact is trusted, unblocked and not
isolated. The reply is a normal message:

```
Command: /run echo hello
Exit: 0
hello
```

The interpreter has no shell and starts no OS process. Allow-list: `help`,
`pwd`, `ls`, `cat`, `mkdir`, `rm`, `echo`, `sha256`, `date`, `whoami`. Commands
run in `<storage>/commands/<sender DeviceID>/`. Absolute paths, `..`, symlink
escapes, shell metacharacters and risky files are rejected; a rejection sets
`commandsIsolated`, disables commands for that chat, and requires explicit
human re-enable. Commands are rate-limited to one per 1.5 s per contact.


## 8. Error codes

| HTTP | `error` | Meaning |
| --- | --- | --- |
| 400 | `invalid_chunk` | missing/invalid offset, empty body |
| 400 | `invalid_message` | malformed message object |
| 400 | `invalid_file` | bad id/size/hash |
| 401 | `unauthorized` | missing/expired/bad signature, replay |
| 401 | `otp_invalid` / `key_mismatch` / `invalid_key` | pairing rejected |
| 403 | `untrusted_peer` | sender unknown, untrusted or blocked |
| 403 | `peer_mismatch` | message `peerId` ≠ signature sender |
| 404 | `not_found` | unknown route/transfer |
| 409 | `transfer_conflict` | prepare differs from existing manifest |
| 409 | `hash_mismatch` | assembled file failed verification |
| 429 | `rate_limited` / `locked` | pairing throttle/lockout |
| 500 | `internal_error` | unexpected failure |

## 9. Versioning

`protocol: 1` in `/hello` and `v: 1` in beacons. Unknown endpoints return 404;
unknown fields are ignored. A future incompatible change bumps the protocol
integer and negotiates in `/hello`, with mDNS/beacon `v` used only as a hint.

## 10. Compatibility notes

* IPv6 addresses are bracketed in URLs (`https://[fe80::1]:53317`).
* JSON is UTF-8, no BOM.
* Timestamps are Unix epoch **milliseconds** unless stated otherwise.
* The body of a request is read fully before signature verification; the server
  caps bodies at `max(8 × chunkSize, 32 MiB)`.
