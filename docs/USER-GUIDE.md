# PeerShare user guide

PeerShare sends chat messages and files directly between devices on the same
network. Nothing goes to the internet, there are no accounts and no servers.

## 1. Install

| Platform | How |
| --- | --- |
| Windows | Run the packaged `PeerShare-Setup.exe` or the portable zip; allow it through the firewall for **Private** networks when prompted. |
| macOS | Open `PeerShare.app`; approve the local-network prompt. If you use a sandboxed build, mDNS may need the multicast entitlement — use QR/manual pairing if peers do not appear. |
| Linux | Run the AppImage or install the `.deb`; allow TCP 53317 and UDP 53318/5353 on your LAN. |
| Android | Install the APK; grant nearby-devices (and notification) permissions. Keep the app open during transfers. |
| iOS | Install from TestFlight/App Store; approve Local Network and Camera (for QR). |

Both devices must be on the same Wi-Fi/Ethernet network, or on one device's
hotspot.

## 2. First run

1. Open PeerShare. The home screen shows your display name, Device ID, HTTPS
   port and visibility status. The app is **silent on the network by default**:
   it sends no mDNS or broadcast announcements until you opt in.
2. To connect, use **My code** / **Pair device**, scan the QR, or use **Add by
   address** with the host's `IP:port`.
3. If you want nearby devices to appear automatically, turn on **Settings →
   Visibility & privacy → Visible on LAN**. That enables mDNS and UDP beacons
   and can be turned off again at any time.
4. Optionally set a display name in **Settings → This device**.

## 3. Pair two devices

Pairing is a one-time trust step. After it, the devices recognise each other by
their pinned keys forever, even if IPs change.

### Option A — code on the other device

1. On device **A**, tap **My code**. A six-digit code and a QR appear; the code
   expires after 60 seconds.
2. On device **B**, tap **Pair device**. Type A’s address and port (shown in
   A’s code dialog and Settings), or scan the QR. If A has **Visible on LAN**
   turned on, its address may be pre-filled automatically.
3. Type the six digits and tap **Pair**.
4. Both devices show a six-digit **safety code (SAS)**. Compare them out loud.
   If they match, tap **They match** on both. If they differ, tap **Codes
   differ — forget** and do not continue: someone may be intercepting traffic.

### Option B — scan the QR

On Android/iOS/macOS tap **Scan** in the pairing dialog and point the camera at
A’s QR. The address and code are filled in automatically.

### Option C — paste a link

Copy A’s `peershare://pair?...` link into the pairing dialog and tap **Pair from
link**.

### Option D — add by address

Tap the **+** next to Nearby → **Add by address**, enter the peer’s IP and port,
and then pair with the code. This is the normal path when **Visible on LAN** is
off. Adding an address alone does **not** trust the device; you still need the
code.

> The six-digit code is only valid for 60 seconds and only once. Three wrong
> attempts lock pairing for a while; that is intentional.

## 4. Chat

* Open a contact and type. Multiline text, emoji and pasted content are
  supported.
* If the peer is offline, messages are marked queued and sent automatically
  when the peer returns. No re-pairing is needed.
* Tick marks: clock = queued/sending, single check = sent, double check =
  delivered.
* **Attach** (paperclip) sends images, GIFs, PDFs, archives, video, or any file.
  Images show an inline preview.

### Command execution (opt-in, per chat)

Command execution lets the other person run a small, fixed set of commands on
your device inside a private per-chat sandbox. It is **off for every chat by
default** and is never enabled by pairing.

* Open the chat, tap the terminal icon, read the warning and tick the
  confirmation box. The receiving side decides: enabling it on your side lets
  **that contact** run commands here.
* Type `/run help` in the chat to see the allow-list (`ls`, `cat`, `mkdir`,
  `rm`, `sha256`, `echo`, `date`, `pwd`, `whoami`).
* There is no shell and no OS process. Absolute paths, `..`, shell syntax and
  executable files are refused.
* If a command violates the policy (for example `..` traversal or reading an
  `.exe`), the chat is **isolated**: commands are disabled immediately and a
  red banner shows why. Review it and re-enable deliberately if appropriate.
* The terminal icon in the chat shows the state; **Settings → Command
  execution → Disable all** is the emergency stop.

Commands are for text inspection inside a sandbox, not a remote terminal. Do
not enable them for someone you would not trust with the files in that chat's
sandbox.

## 5. Send files

1. Open the chat and tap the paperclip, or choose files from the home screen.
2. The transfer appears under **Transfers** with a progress bar.
3. If the connection drops (Wi-Fi change, app restart, sleep), the transfer
   resumes from the last acknowledged 1 MiB chunk. You do not need to resend.
4. Received files are verified with SHA-256 before they appear in your Downloads
   folder. A failed verification shows an error and keeps the partial data for a
   retry.
5. Executables, scripts and macro documents are placed in
   `.peershare-quarantine/` instead of Downloads and marked “quarantined, do not
   run”. This is a safety warning, not an antivirus; do not run them unless you
   fully trust the sender.
6. Change the destination in **Settings → Transfers → Downloads folder**.

Large files take time. Throughput is bounded by the Dart TLS stack and hashing
on the current build (roughly 3–5 MiB/s on a typical laptop; see the README).
Expect a 1 GB file to take several minutes.

## 6. Reconnecting after a network change

PeerShare keys connections by Device ID, not by IP. When you switch Wi-Fi,
reconnect to a hotspot, or the router reassigns addresses:

* by default the app sends no announcements; it retries queued messages and
  interrupted transfers against the contact's last-known address;
* if the peer's address changed, use **Add by address** with the new IP (shown
  in their **My code** dialog) and retry — you do not need to re-pair;
* if you enabled **Visible on LAN**, the app also re-announces and listens for
  peers automatically.

## 7. Discovery troubleshooting

These rows apply only when **Visible on LAN** is on. With it off, “no nearby
devices” is expected — use a code, QR or address instead.

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| No nearby devices | Guest/enterprise Wi-Fi blocks multicast; VLAN isolation; firewall | Use a hotspot, **Add by address**, or QR pairing. Allow the app through the firewall. |
| One device sees the other, not vice versa | Asymmetric firewall/multicast | Add the silent device’s address manually and pair. |
| Peers disappear | Sleep, Wi-Fi roaming, 30 s beacon timeout | Wake the device; it re-announces on start. |
| “Multicast unavailable” | OS refused the multicast socket | Manual address/QR pairing still works; check VPN/network adapter settings. |
| Nothing works on Android | Battery optimisation killed the socket | Keep PeerShare open; disable battery optimisation for it. |

## 8. Privacy and safety

* With **Visible on LAN** off (the default), PeerShare sends no mDNS,
  multicast or broadcast packets at all. The HTTPS listener stays open so
  already-paired devices can reconnect.
* When you opt in, beacons do not contain your permanent Device ID. They contain
  your display name unless you enable **Hide my name in beacons**.
* Paired contacts can recognise you via a rotating tag; unpaired devices cannot
  track you across sessions.
* Turning visibility off does not break existing contacts, but they will not see
  you automatically; use their cached address or enter it manually.
* **Forget device** deletes the pin, local chat history and the chat's command
  sandbox. The other side can no longer talk to you until you pair again.
* Only pair with people you can verify the safety code with. A matching code is
  the strongest proof that no one is in the middle.

## 9. Settings reference

| Setting | Effect |
| --- | --- |
| Display name | Alias shown to contacts and in beacons |
| Downloads folder | Where received files are saved |
| Parallel chunks | Concurrent upload requests (1–16); higher can help on fast links but uses more memory |
| Visible on LAN | Opt-in mDNS and UDP beacons; **off by default** |
| Hide my name in beacons | Replaces the alias with “PeerShare device” for unpaired observers (only when visible) |
| Command execution | Per-chat toggle; off by default. “Disable all” revokes every chat |
| Copy device ID | Copies your full ID for troubleshooting |
| Retry queued work | Re-attempts queued messages and interrupted transfers now |

## 10. FAQ

**Does PeerShare work without a router?** Yes, on a phone hotspot or Wi-Fi
Direct (if the OS exposes it). Connect both devices to the same hotspot.

**Does it work over the internet?** No. It is LAN-only by design. A VPN that
bridges two LANs may work if it passes multicast or you use manual addresses,
but this is unsupported.

**Where are my messages stored?** Locally, in the app's support directory, as
JSONL. They are not uploaded anywhere. Forgetting a contact deletes that
conversation.

**Can someone read my files?** On the wire, no: TLS 1.3 with pinned keys. On
disk, files are protected by your OS account and app sandbox, not by PeerShare
encryption in Phase 1.

**Why is it slower than AirDrop?** The current build uses pure-Dart TLS and
SHA-256. A native transport is on the roadmap. Resume and integrity are already
production-grade.

**Is there a CLI?** Yes, for testing two machines without the UI — see the
README and `packages/peershare_core/tool/peershare_cli.dart`.
