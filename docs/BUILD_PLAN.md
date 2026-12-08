# Apple TV IP Control Plugin for Q-SYS: Build Plan

Dec 3, 2026

> Note: the protocol constants below were first written from knowledge of pyatv. On Dec 4–6, 2026 they were checked against pyatv 0.18.0's source: the frame types, HID and media-control codes, HKDF labels, AAD and pairing nonces are confirmed, and the session nonce layout has been corrected. Items still open are in the checklist under "Risks and open questions". Phases 1 and 2 are built; see "Phase 1–2 results".

## Goal and scope

v1 is a free, open-source plugin that pairs with an Apple TV by PIN and sends every remote command over IP. It runs entirely in Lua on the Core, with no bridge PC and no QIO-IR or Global Caché hardware.

**In v1**

- PIN pairing started from the plugin itself, with no PC tool
- Every remote key, with press, release and hold
- Wake, play/pause, next, previous, volume up/down (volume passes to the TV over CEC). There is deliberately no Sleep button: commissioning keeps every Apple TV awake (`docs/SETUP.md`), and waking one over IP is unreliable.
- App list and launch by bundle ID
- Auto-discovery of the Apple TV, plus a manual IP fallback
- A connection Status control that Reflect can monitor
- One Apple TV per plugin instance, so a design can hold as many as it needs

**Later (v2)**

- Now-playing title, artist and album art. On tvOS 15+ this likely needs the AirPlay/MRP tunnel, which is a much bigger job than Companion.
- Text entry for search fields

**Out of scope:** AirPlay streaming and Siri audio.

**How it compares**

| Plugin | Price | Runs on | Pairing | Hardware-tested |
| --- | --- | --- | --- | --- |
| [Achkayem Solutions](https://vault.achkayem-solutions.com/vault/drivers/q-sys) | $29.99 per Core intro, trial available | Core, no proxy | PIN | Not stated |
| [apple-tv-open-control](https://github.com/rob-paprocki/apple-tv-open-control/releases/tag/v1.0.0) | Free | Built on pyatv | PC tool, credentials pasted in | Emulation only, per its author |
| This plugin | Free, open source | Core, no proxy | PIN, from the plugin | Yes, before Communities submission |

## Protocol overview

Apple's Companion Link is the protocol the iPhone's Apple TV Remote uses on tvOS 15 and later. pyatv documents it and ships a working client, which makes it the reference for this plugin. Every layer below has to be written in Lua.

```
 Layer              What it is                                                    Module
 ─────────────────  ────────────────────────────────────────────────────────────  ───────────────
 Commands           Remote keys (_hidC), media control (_mcc), app launch          companion/
 Message envelope   OPACK dictionary: _i name, _t type, _x transaction ID, _c      codec/opack
 Encryption         ChaCha20-Poly1305, a counter per direction, header as AAD  <── Pairing (session keys)
 Framing            1-byte frame type + 3-byte length, then the payload            codec/frame
 Transport          TCP socket to the Apple TV Companion port                      Q-SYS TcpSocket
 Discovery          mDNS query for _companion-link._tcp returns IP and port        net/mdns

 Pairing: pair-setup once with PIN (SRP-6a + Ed25519 identity);
          pair-verify on every connect (X25519 + Ed25519) -> session keys
```

Outgoing commands go down the stack and replies come back up. Pairing sits beside the stack and hands the encryption layer its keys.

| Frame type | Name | Used in |
| --- | --- | --- |
| 3 | PS_Start | First pair-setup message |
| 4 | PS_Next | Remaining pair-setup messages |
| 5 | PV_Start | First pair-verify message |
| 6 | PV_Next | Remaining pair-verify messages |
| 8 | E_OPACK | Every encrypted message after verify |

OPACK is Apple's compact binary format for dictionaries, arrays, strings, numbers and raw bytes, a bit like a binary plist. The type tags are ported from pyatv's `opack.py` and tested against its output (`src/codec/opack.lua`).

OPACK can replace a repeated value with a back-reference to an earlier one. pyatv's encoder counts dictionaries and arrays when numbering those references, but its decoder does not, so the two disagree whenever a container comes before a repeat. Our encoder therefore never writes back-references, which every decoder must accept. Our decoder reads them using pyatv's decoder rules. pyatv's own `_hidC` message contains one, so the Apple TV does send and accept them. Confirm the numbering rule against a phase 0 capture.

## Crypto layer

Q-SYS gives you SHA-512, HMAC and secure random bytes natively. Everything else has to be pure Lua. Only SRP is heavy, and it runs once per Apple TV, at pairing.

The built-in [Crypto library](https://help.qsys.com/Content/Control_Scripting/Using_Lua_in_Q-Sys/Crypto.htm) offers AES-128/256 in CBC and ECB, MD5/SHA1/SHA256/SHA512 digests, HMAC, Base64 and `Crypto.GetRandomBytes`. It has no ChaCha20, no elliptic curves and no big-integer math. Q-SYS scripts run [Lua 5.3](https://help.qsys.com/content/Control_Scripting/Using_Lua_in_Q-Sys/Q-SYS_Extensions_to_Lua.htm), which has native 64-bit integers, bitwise operators and `string.pack`. That's what makes pure-Lua crypto practical.

| Primitive | Used for | Native in Q-SYS? | Plan | When it runs |
| --- | --- | --- | --- | --- |
| SHA-512 | SRP, Ed25519, HKDF | Yes, `Crypto.Digest` | Native | Often, cheap |
| HMAC-SHA512 | HKDF | Yes, `Crypto.HMAC` (confirm SHA-512 is accepted) | Native | Often, cheap |
| HKDF-SHA512 (RFC 5869) | Every key derivation | No | About 20 lines on top of HMAC | Pairing and each connect |
| Random bytes | Keys, SRP secret, session IDs | Yes, `Crypto.GetRandomBytes` | Native | Pairing and each connect |
| ChaCha20-Poly1305 (RFC 8439) | Pairing messages 5 and 6, verify messages 2 and 3, every session frame | No | Port a pure-Lua implementation | Every frame |
| X25519 (RFC 7748) | Ephemeral key exchange in pair-verify | No | Port a pure-Lua implementation | Once per connect |
| Ed25519 (RFC 8032) | Long-term identity keys and signatures | No | Port a pure-Lua implementation | Pairing, then once per connect |
| SRP-6a, 3072-bit group, SHA-512 | Pair-setup with the PIN | No | Big-integer library + SRP client | Once per Apple TV |

**Libraries used.** philanc's *plc* (Pure Lua Crypto, MIT) supplies SHA-512, ChaCha20, Poly1305 and X25519, vendored in `src/vendor/plc/`. plc has no Ed25519, so `src/crypto/ed25519.lua` is a port of TweetNaCl's signing code (public domain) on top of plc's field arithmetic. Instead of lua-bint, `src/crypto/bigint.lua` is a small purpose-built module: SRP only needs Montgomery multiplication and exponentiation, so it needs no general division. Credits are in `NOTICE.md`.

**SRP details that must match pyatv's srptools 1.0.1 exactly.** Wherever srptools hashes an integer it uses minimal big-endian bytes, with leading zero bytes dropped. Only k = H(N ‖ PAD(g)) and u = H(PAD(A) ‖ PAD(B)) pad to 384 bytes. So K = H(S), M1 = H(H(N)⊕H(g) ‖ H(I) ‖ salt ‖ A ‖ B ‖ K) and M2 = H(A ‖ M1 ‖ K) all use minimal-length values, and A is sent to the Apple TV in minimal length too. A padded implementation disagrees about 1 time in 256. The test vectors include such a case (S with a leading zero byte, and A shorter than 384 bytes). Real Apple TVs pair with pyatv, so matching srptools is the safe choice.

**Making SRP fast enough**

- The client secret *a* only needs 256 random bits. That keeps g^a mod N cheap even though N is 3072 bits.
- The expensive step is S = (B − k·g^x)^(a + u·x) mod N, with an exponent of roughly 1,000 bits. Use Montgomery multiplication.
- Use 24-bit limbs (128 limbs for 3072 bits). A product of two limbs then fits in a signed 64-bit integer with room for carries.
- Run pairing inside a coroutine and resume it from `Timer.CallAfter` every few milliseconds. The script stays responsive and the UI can show "Pairing…".

**Test vectors (all checked in Designer emulation before touching hardware)**

- ChaCha20-Poly1305: RFC 8439 section 2.8.2 AEAD vector
- X25519: RFC 7748 section 5.2 vectors, plus the 1,000-iteration check
- Ed25519: RFC 8032 section 7.1, tests 1 to 3
- HKDF: RFC 5869 only covers SHA-256, so generate SHA-512 vectors with Python's `cryptography` package
- SRP: generate a full transcript with a fixed secret *a* using Python `srptools` (the library pyatv uses), then match it byte for byte

**Performance budget.** Time each primitive on a real Core and record it here. The numbers that matter: pairing under 30 seconds total, connect (verify) under 2 seconds, and a key press adding under 20 ms. Run `lua5.3 tests/bench.lua` on a PC; the Core column needs the same calls run from a script on the Core.

These are the first-draft numbers, before the rewrite for the Core's instruction cap; the measured Core Nano figures are under "Core execution cap".

| Operation | PC, Lua 5.3 (Xeon 2.1 GHz), ms | Core Nano, ms |
| --- | ---: | ---: |
| SHA-512, 1 KB | 0.26 | |
| HKDF session key | 0.27 | |
| AEAD seal, 64 B (key press frame) | 0.05 | |
| AEAD seal, 1 KB | 0.46 | |
| X25519 public key + shared secret | 128 | |
| Ed25519 sign | 231 | |
| Ed25519 verify | 229 | |
| SRP client setup (A = g^a) | 562 | |
| SRP process (S, K, M1) | 3,371 | |
| OPACK encode + decode `_hidC` | 0.02 | |

On the PC that is about 4.3 s of computation for pairing, 0.6 s for connect and well under 1 ms per key press. If the Core is 5× slower, connect lands near 3 s, over budget. The first speed-up to try is Ed25519, which allocates a table on every field multiply.

## Pair-setup and pair-verify

Pairing follows the HomeKit-style handshake that pyatv implements: pair-setup runs once with the PIN and produces long-term keys; pair-verify runs on every connect and produces session keys. All labels below come from that scheme. Confirm each one against pyatv's source and a captured transcript before coding it.

**Message format.** Each pairing step is a TLV8 blob carried in an OPACK dictionary under the key `_pd`. The first pair-setup frame also carries `_pwTy: 1`. TLV8 values longer than 255 bytes are split into back-to-back items of the same type. The 384-byte SRP public keys hit this, so the TLV8 codec must split and join them.

| TLV type | Meaning |
| --- | --- |
| 0 | Method |
| 1 | Identifier |
| 2 | Salt |
| 3 | Public key |
| 4 | Proof |
| 5 | Encrypted data |
| 6 | State (step number) |
| 7 | Error |
| 10 | Signature |

**Pairing-message nonces** are 12 bytes: 4 zero bytes, then an 8-character ASCII label such as `PS-Msg05`.

**Pair-setup (once per Apple TV)**

1. Send M1: Method 0, State 1, in a PS_Start frame. The Apple TV shows a 4-digit PIN.
2. Receive M2: Salt (16 bytes) and the Apple TV's SRP public key B (384 bytes).
3. The user types the PIN into the plugin. Compute SRP-6a with username `Pair-Setup` and the PIN as password: client public key A, proof M1 and shared key K.
4. Send M3: State 3, public key A, proof M1.
5. Receive M4: the Apple TV's proof M2. Verify it. A mismatch means a wrong PIN. (pyatv skips this check; we do it.)
6. Generate the plugin's long-term Ed25519 key pair and a pairing ID (a UUID string).
7. Derive `controllerX` = HKDF(K, salt `Pair-Setup-Controller-Sign-Salt`, info `Pair-Setup-Controller-Sign-Info`). Sign `controllerX ‖ pairingID ‖ publicKey`.
8. Encrypt a sub-TLV of {identifier, public key, signature} with key HKDF(K, `Pair-Setup-Encrypt-Salt`, `Pair-Setup-Encrypt-Info`) and nonce `PS-Msg05`. Send it as M5.
9. Receive M6 and decrypt it with nonce `PS-Msg06`. It holds the Apple TV's identifier, its long-term public key and a signature over `accessoryX ‖ identifier ‖ publicKey`, where accessoryX uses the `Pair-Setup-Accessory-Sign` salt and info. Verify the signature. (pyatv also skips this; we do it.)
10. Store the credentials: pairing ID, Ed25519 private seed (32 bytes), Apple TV identifier and Apple TV public key (32 bytes).

**Pair-verify (every connect)**

1. Generate an ephemeral X25519 key pair. Send M1 (State 1, ephemeral public key) in a PV_Start frame.
2. Receive M2: the Apple TV's ephemeral public key plus encrypted data. Compute the X25519 shared secret.
3. Decrypt M2 with key HKDF(shared, `Pair-Verify-Encrypt-Salt`, `Pair-Verify-Encrypt-Info`) and nonce `PV-Msg02`. Check its signature over `ATV ephemeral ‖ ATV identifier ‖ our ephemeral` with the stored Apple TV public key.
4. Sign `our ephemeral ‖ pairing ID ‖ ATV ephemeral` with the long-term key. Encrypt with nonce `PV-Msg03` and send as M3.
5. Receive M4 (State 4). Anything with an Error item means the pairing was removed on the Apple TV, so prompt to pair again.
6. Derive the session keys from the same shared secret: HKDF with an empty salt and info `ClientEncrypt-main` for what the plugin sends, and `ServerEncrypt-main` for what it receives.

## Encrypted session and commands

Once pair-verify succeeds, every frame is an encrypted OPACK message, and remote keys are short `_hidC` requests. The codes below are from my reading of pyatv's Companion module. Treat them as a starting point to confirm against a capture.

**Encrypted frames**

- Frame type E_OPACK (8). The length in the header counts the ciphertext plus the 16-byte Poly1305 tag.
- ChaCha20-Poly1305 with a 12-byte nonce: the 64-bit counter in little-endian order **first**, then 4 zero bytes. This is pyatv's `Chacha20Cipher(nonce_length=12)`, which encodes the counter as a 12-byte little-endian integer. (An earlier draft of this plan had the zeros first; that is the pairing-message layout, not the session one.) Each direction keeps its own counter, starting at 0.
- The 4-byte frame header is the AAD. Confirm this first; if it's wrong, every frame fails authentication.

**Message envelope (OPACK dictionary)**

| Key | Meaning |
| --- | --- |
| `_i` | Message name, for example `_hidC` |
| `_t` | 1 = event, 2 = request, 3 = response |
| `_x` | Transaction ID, echoed in the response |
| `_c` | Content dictionary |

**Startup sequence after verify:** `_systemInfo` (describe the client), then `_sessionStart` with `_srvT: com.apple.tvremoteservices` and a random `_sid`, then `_interest` to register for events such as `_iMC` (media-control state). Copy the exact payloads from a capture.

**Remote keys.** Send `_hidC` with content `{_hBtS: 1, _hidC: code}` for press and `_hBtS: 2` for release. A hold is press, wait, release; pyatv uses about 1 second for a long press.

| Code | Key | Code | Key |
| --- | --- | --- | --- |
| 1 | Up | 11 | Screensaver |
| 2 | Down | 12 | Sleep |
| 3 | Left | 13 | Wake |
| 4 | Right | 14 | Play/Pause |
| 5 | Menu | 15 | Channel up |
| 6 | Select | 16 | Channel down |
| 7 | Home | 17 | Guide |
| 8 | Volume up | 18 | Page up |
| 9 | Volume down | 19 | Page down |
| 10 | Siri | | |

**Media control.** `_mcc` with a command number: 1 play, 2 pause, 3 next, 4 previous. The full list (skip, seek, volume level) is in pyatv's Companion API file.

**Apps.** `FetchLaunchableApplicationsEvent` returns bundle IDs and names, which fill a combo box. `_launchApp` with `_bundleID` opens one.

**Power.** Wake (13) is a HID key. Sleep (12) is not exposed in the plugin, because Apple TVs are commissioned to never sleep. How to read power state back is an open question for phase 0. The fallback is to treat "connected and responding" as on.

## Core execution cap

Measured Dec 6, 2026 on a Core Nano with `tools/core_probe.lua`, `tools/core_probe2.lua` and the v2 Core check:

- A Lua thread is stopped with "Max execution limits exceeded" after about **200,000 Lua VM instructions**. It counts instructions, not time: a light loop and a heavy loop both stopped near 200,000, after 4.7 ms and 12.8 ms.
- The hook is installed from C (`debug.gethook()` reports "external hook"), so a script cannot read it or apply it elsewhere.
- The main thread gets a fresh count for each timer callback. A coroutine inherits the hook when it is created, and its count is **not** restarted between resumes: a long-lived coroutine dies once it passes about 200,000 instructions in total. The v2 Core check, which sliced work inside coroutines, failed this way.
- `Timer.CallAfter(f, 0)` comes back almost at once: 100 round trips took about 1 ms of wall time.
- The error can be caught with `pcall`.

So long computations are written as **tasks** (`src/task.lua`): objects that keep their own state and do at most 100,000 instructions per `run(budget)` call, driven by `Timer.CallAfter(f, 0)` with no coroutines. Each unit of work declares its cost, measured with a count hook on a PC (the Core runs the same Lua 5.3 bytecode). The synchronous functions (`x25519.shared` and so on) are wrappers that run a task to completion; the tests check both. `t.capped` in the tests runs a task one budget at a time under a simulated 200,000-instruction cap, and `tools/sim_core.lua` runs a whole Core script under a simulation of the cap as measured, including the coroutine behaviour. It reproduces the v2 failures.

To fit the cap at a usable speed, the field arithmetic for X25519 and Ed25519 was rewritten in ref10's radix-2^25.5 form with an unrolled, generated multiply (`tools/gen_fe25519.py`), about 10× fewer instructions than the TweetNaCl 16-limb form. The SRP big integers moved to 30-bit limbs with a fused Montgomery loop, about 2.3× fewer.

| Operation | Instructions before | After | Timer callbacks |
| --- | ---: | ---: | ---: |
| X25519 public key + shared secret | 24 M | 2.4 M | ~24 |
| Ed25519 sign | 40 M | 5 M | ~55 |
| Ed25519 verify | 40 M | 5 M | ~53 |
| SRP client setup + process | 876 M | 375 M | ~4,000 |

Connect therefore needs about 130 callbacks and pairing about 4,000. Because the timer round trip is so short, wall time is close to compute time.

**Measured on a Core Nano** (Core check v3, Dec 6, 2026; all checks passed; wall time from the Core's log timestamps):

| Job | Timer callbacks | Compute ms | Wall ms |
| --- | ---: | ---: | ---: |
| AEAD seal, 64 B (key press frame) | 1 | 0.4 | 1 |
| AEAD seal / open, 3.5 KB (app list) | 4 / 4 | 7.6 / 8.8 | 9 / 10 |
| X25519 public key | 12 | 30.5 | 33 |
| X25519 shared secret | 12 | 31.0 | 33 |
| Ed25519 sign | 55 | 155.5 | 169 |
| Ed25519 verify | 53 | 154.4 | 170 |
| SRP client setup | 676 | 1,910.9 | 2,235 |
| SRP process | 3,341 | 8,458.4 | 9,673 |

That puts connect (pair-verify: one X25519 key pair and shared secret, one Ed25519 sign and one verify) at about **0.4 s**, pairing at about **12.5 s**, and a key press at well under 1 ms of crypto. All three are inside the budget below.

On the PC, the Core was about 6–7× slower per instruction for pure-Lua work than a 2.1 GHz Xeon. The native `Crypto.Digest` and `Crypto.HMAC` work with SHA-512 on the Core.

## Phase 0 capture (tvOS 27.2.1, Apple TV 4K A2737)

Captured Dec 6, 2026 with pyatv 0.18.0 (with srptools 1.0.1; pyatv 0.18.0 breaks with srptools 2.0).

- Companion is advertised over mDNS on a random high port (53371 on the test unit), so discovery is required.
- Pair-setup with PIN, pair-verify, and the encrypted session all work as pyatv's source describes.
- Session startup sequence that works: `_systemInfo` (request), `_touchStart`, `_sessionStart` with `_srvT: com.apple.tvremoteservices` and a random 32-bit `_sid`, `TVRCSessionStart` with `ProtocolVersionKey: "1.2"`, `_tiStart`, then `_interest` events with `_regEvents: ["_iMC"]`.
- `_hidC` press (`_hBtS: 1`) and release (`_hBtS: 2`) for Up (1) and Select (6) are acknowledged.
- `FetchAttentionState` still answers on tvOS 27: `{state: 3}` (awake). pyatv also subscribes to `SystemStatus` and `TVSystemStatus`.
- `FetchLaunchableApplicationsEvent` returns a dictionary of bundle ID → app name (117 apps, about 3.5 KB encrypted).
- `_mcc` 5 (get volume) returns `_vol` as a 32-bit float (OPACK tag 0x35).
- The Apple TV sends OPACK back-references (`0xA0+n`, `0xC1 nn`), and they resolve correctly with pyatv's decoder numbering, which `codec/opack.lua` follows.
- Responses carry `_t: 3`, the request's `_x`, and `_rT`. Errors carry `_em` (message), `_ec` (code) and `_ed` (domain).

The raw log contains the user's Apple ID and account identifiers and is not stored in the repository.

## Progress (Dec 6, 2026)

- Phase 0: done (capture on tvOS 27.2.1; see above).
- Phases 1–2: done, and running on a Core Nano within the execution cap.
- Phases 3–6, first slice: `dist/AppleTV-IP.qplug` discovers, pairs, connects and sends the d-pad, Select, Menu, Home and Play/Pause. It passes an end-to-end test against a fake Apple TV (`tools/e2e.sh`).
- First hardware test (v0.1.0, Core Nano + Apple TV 4K on tvOS 27.2.1, Dec 6, 2026): discovery by IP, PIN pairing (about 12 s), the credential file in `media/AppleTV-IP/`, reconnect after redeploy (about 0.5 s) and the remote keys all worked. This also settles that `TcpSocket` passes binary data with zero bytes, `Crypto.GetRandomBytes` works for the plugin, and Lua can write files under `media/`. One bug: assigning nil to `TcpSocket.EventHandler` raises "bad argument for callback (function expected)" on the Core, which stopped the plugin moving from pairing to the normal connection. Fixed in v0.1.1; the fake Q-SYS environment now rejects nil callbacks the same way. The Core reports a closed connection with the event name "EOF".
- 1.0.0 (Dec 6, 2026): About page, MIT licence, SmartSpaces conventions; confirmed on hardware, including Pair and Unpair. 1.0.1: the Apple TV lists the plugin as "The Q-SYS IP Plugin" (pair-setup M5 name TLV).
- 1.1.0 / 1.1.1 (Dec 6, 2026): Setup, Remote, Apps and About pages; Volume +/-, Previous/Next; 0–50 app buttons pre-filled from the installed apps. Confirmed on a Core Nano (firmware 10.5.2-2611.001) with an Apple TV 4K (A2737) on tvOS 27.2.1 (24K157): every remote key, app launching, Pair/Unpair, and reconnecting after a redeploy and after a Core reboot. Overnight run started Dec 6.
- 24-hour soak on the Core Nano (Dec 7–8, 2026): Lua compute about 0.9 %, memory about 22 % for the whole design; control kept working after a Core reboot.
- 1.2.0 (Dec 8, 2026): Keyboard page (RTI text input over Companion: binary plist codec byte-compatible with plistlib), skip ±10 s, rewind/fast-forward, volume fader and available-control LEDs from `_iMC`; with an IP set, Device name shows the Apple TV's reported name; app name outputs are pin-only. Decoded messages are now handled in a timer callback of their own, so a reply handler never shares a callback with decryption (largest E2E callback 115,000 instructions). Plan: `docs/superpowers/plans/2026-12-08-keyboard-playback-1.2.md`.
- 1.2.0 on hardware (Dec 8, 2026): keyboard, skip ±10 s (Plex), rewind/fast-forward (Apple Music) and the Device name fix confirmed. The volume fader did nothing: with a Sonos Arc on HDMI-CEC the Apple TV reports `volumeCapabilities: Relative` (seen in the AirPlay/MRP capture), so absolute volume is impossible there. 1.2.1 removes the fader, fixes two layout overflows, and adds a test that every control and graphic stays inside its page.
- 1.3.0 (Dec 8, 2026): Now Playing over AirPlay 2 / MRP, behind the Now Playing property, with two-step pairing (PIN 1 of 2 Companion, PIN 2 of 2 AirPlay). New: protobuf codec, HAP framing and data stream frames (checked against frames from the tvOS 27.2.1 capture), MRP builders byte-identical to pyatv's, pyatv's PlayerStateManager rules (checked message by message against pyatv on the capture's 22 player messages plus 6 synthetic ones), HTTP/RTSP, the AirPlay session (`src/airplay/connection.lua`) and the Now Playing page (`src/plugin/nowplaying.lua`). The E2E fake now also runs an AirPlay receiver; all 7 scenarios pass (56 checks, largest callback 115,000 instructions). Fixed on the way: pressing Pair within 0.5 s of load was cut off by the startup connect. Plan: `docs/superpowers/plans/2026-12-08-now-playing-1.3.md`.
- 1.3.0 on hardware (Dec 8, 2026): two-step pairing and the Now Playing page with Apple Music confirmed, alongside every other page.
- Next: the rest of phase 7.

## Phase 1–2 results

Built Dec 4–6, 2026, in pure Lua 5.3 with no Q-SYS calls. Run every test with `lua5.3 tests/run.lua` (set `SLOW=1` to add the 1,000-iteration X25519 check).

| Module | Checked against |
| --- | --- |
| `crypto/sha512` | FIPS 180-2, RFC 4231 HMAC cases 1, 2, 6 |
| `crypto/hkdf` | pyatv `hkdf_expand` for all six pairing and session label pairs; `cryptography` HKDF-SHA512 |
| `crypto/aead` | RFC 8439 §2.8.2; pyatv session-frame (counter) and `PS-Msg05` (label) encryption; tamper cases |
| `crypto/x25519` | RFC 7748 §5.2 and §6.1, including the 1,000-iteration test |
| `crypto/ed25519` | RFC 8032 §7.1 tests 1–3; `cryptography` signatures up to 1 KB; rejects S ≥ L |
| `crypto/bigint` | Python modular arithmetic over the 3072-bit prime |
| `crypto/srp` | srptools 1.0.1 transcripts, including leading-zero S and A |
| `codec/tlv8` | pyatv `write_tlv` at 1, 255, 256 and 384 bytes |
| `codec/opack` | pyatv `opack.pack`, including 14/15-item containers and string/bytes size boundaries |
| `codec/frame` | Header layout; streaming reader with every possible split point |

Expected values for the Python-checked rows are generated by `tools/gen_vectors.py` and committed in `tests/vectors/`.

## Plugin architecture

Write the plugin as separate Lua modules and compile them into one `.qplug`. Keep crypto, codecs, networking and the Companion logic apart, so each can be tested alone in emulation.

| Module | Holds |
| --- | --- |
| `crypto/` | hkdf, chacha20poly1305, x25519, ed25519, bigint, srp (SHA-512, HMAC and random bytes come from Q-SYS) |
| `codec/` | tlv8 (with split/join of long values), opack, frame (header parsing, buffering partial TCP reads) |
| `net/` | mdns discovery, connection state machine, reconnect with backoff |
| `companion/` | pair-setup, pair-verify, session startup, command senders, event handling |
| `ui/` | properties, controls, layout pages, help text |

**Build tooling.** The [q-sys-plugin-guide](https://github.com/q-sys-community/q-sys-plugin-guide) template and the Q-SYS VS Code extension support building one `.qplug` from several source files. Keep the crypto modules free of Q-SYS calls so they also run under plain Lua 5.3 on your PC for fast testing.

**Connection state machine:** Idle → Discovering → Connecting → Verifying → Ready. A dropped socket or a failed verify goes back to Discovering after a backoff of 2, 4, 8, then 30 seconds. A verify error that means "not paired" stops there and shows "Pair required".

**Discovery**

- Send an mDNS query for `_companion-link._tcp.local` to 224.0.0.251:5353 from a UdpSocket, and read the SRV record for the port and the A record for the IP.
- The Core probably runs its own mDNS responder on port 5353. Query from an ephemeral port with the unicast-response (QU) bit set, so answers come straight back to the plugin.
- Match the device by its name or by the identifier saved at pairing. Re-discover on every reconnect, because the Companion port can change after a reboot.
- Fallback: a Manual mode property with an IP field, and a probe of the usual Companion ports.

**Credential storage.** This is the gotcha to solve early. Pairing writes the keys at runtime. The Core keeps runtime control values across reboots, but pushing the design again from Designer resets controls to the design's values and would wipe the pairing. Options to test in phase 6:

- Write the credentials to a file in the Core's media storage, keyed by the Apple TV identifier, and read them back at startup.
- Also show them in a text field with a note to copy them into the design after pairing, as a backup.

**Controls and properties**

- Properties: Discovery (Auto or Manual), Device name, IP address, Debug output
- Status: a Status control with OK, Initializing, Missing or Fault, so Reflect and Core Manager can see it
- Pairing: Pair button, PIN entry field, Unpair button, pairing progress text
- Remote: d-pad, Select, Menu, Home, Play/Pause, Volume up/down, Wake, Guide, page and channel keys (no Sleep)
- Apps: app list combo box, Launch button, Refresh button

## Build phases

Build from the bottom up and pass a test at every gate. Phase 0 answers the one question that decides whether the plugin works at all: does Companion still pair and take commands on current tvOS (27.2.1 on the test unit)? Waking from sleep matters less, because commissioning sets every Apple TV to never sleep (see `docs/SETUP.md`).

1. **Capture and spike (laptop, no Q-SYS).** Install pyatv, pair the Companion protocol with `atvremote`, and log every frame through `atvproxy`. Optionally, put the Apple TV to sleep and try waking it over IP, to learn whether the plugin's Wake button helps after someone sleeps it with the Apple TV remote.
    - Done when: you have saved transcripts of pair-setup, pair-verify, startup and key presses, and a yes or no on Companion working on tvOS 27.
2. **Crypto library in emulation.** Port or write each primitive and run the RFC and Python vectors in Designer emulation. Then time each one on a real Core.
    - Done when: every vector passes and the timing table in the crypto section is filled in.
3. **Codecs.** TLV8 with long-value splitting, OPACK encode and decode, frame buffering.
    - Done when: every captured message decodes and re-encodes to the same bytes.
4. **Pair-setup on hardware.** PIN shows on the TV, the user types it in, credentials are stored.
    - Done when: pairing works three times in a row, and a wrong PIN shows a clear error.
5. **Pair-verify and session.** Connect, verify, decrypt the first frame, run the startup sequence.
    - Done when: the session stays up for 10 minutes and the first `_systemInfo` reply decodes.
6. **Commands.** All HID keys with hold (except Sleep), media control, app list and launch, wake.
    - Done when: every remote button works from a TSC panel and from the UCI Viewer.
7. **Robustness.** Discovery, Apple TV reboot, Core reboot, DHCP address change, redeploying the design, two or more Apple TVs, a 24-hour soak test.
    - Done when: the plugin recovers from every one of these without touching it.
8. **Polish and submit.** UI pages, help text, Status for Reflect, an example design, then the Communities submission.
    - Done when: the plugin is approved and posted.

## Risks and open questions

Waking from deep sleep is unreliable over IP. An existing [RTI Apple TV driver](https://driverstore.rticontrol.com/driver/david-bowdler-apple-tv-control) switches to IR when the Apple TV is asleep or IP drops out. This is handled at commissioning instead of in the plugin: every Apple TV is set to never sleep (`docs/SETUP.md`), so the plugin never has to wake one from deep sleep in normal use. The biggest remaining risk is Apple changing Companion in a tvOS update.

| Risk | Impact | Mitigation |
| --- | --- | --- |
| No reliable wake over IP | Apple TV unreachable after someone puts it to sleep with its own remote | Commissioning sets Sleep After to Never (`docs/SETUP.md`); the plugin has no Sleep button. Wake stays in as a best effort. |
| Apple changes Companion in a tvOS update | Plugin breaks until fixed | It's an undocumented protocol. An older [Homebridge Apple TV plugin](https://github.com/lukasroegner/homebridge-apple-tv-remote) stopped working at tvOS 15. Watch pyatv's issue tracker after each tvOS release. |
| Pure-Lua SRP too slow on the Core | Pairing feels stuck | Short secret exponent, Montgomery multiplication, coroutine slices, progress text |
| Port 5353 conflict with the Core's mDNS responder | No auto-discovery | QU-bit queries from an ephemeral port; manual IP mode |
| Redeploying the design wipes pairing | Re-pair after every design push | File storage on the Core plus a copyable credentials field |
| One of the protocol details here is wrong | Hours lost debugging | Check every constant against a phase 0 capture before coding it |

**To confirm against pyatv's source and a capture before writing code**

- [x] Frame type numbers: PS_Start 3, PS_Next 4, PV_Start 5, PV_Next 6, E_OPACK 8 (pyatv 0.18.0 `companion/connection.py`)
- [x] Session AAD is the 4-byte header. The nonce layout was wrong in the first draft and is now corrected: counter first, then zeros.
- [x] HKDF salt and info strings for session keys: empty salt, `ClientEncrypt-main` / `ServerEncrypt-main` (`companion/protocol.py`)
- [x] Pairing nonces `PS-Msg05/06` and `PV-Msg02/03`, with 4 zero bytes first (`auth/hap_srp.py`)
- [x] Exact `_systemInfo`, `_sessionStart` and `_interest` payloads (phase 0 capture)
- [x] HID codes 1–19 and media-control codes (1 play, 2 pause, 3 next, 4 previous, 5/6 get/set volume, 7 skip, 8–11 fast-forward and rewind) (`companion/api.py`)
- [x] How to read power state: `FetchAttentionState` answers on tvOS 27.2.1 (`state` 1 asleep, 2 screensaver, 3 awake); also subscribe to `SystemStatus` / `TVSystemStatus` events.
- [x] Companion still pairs and works on tvOS 27.2.1 (Apple TV 4K A2737); phase 0 capture
- [x] OPACK back-reference numbering: the Apple TV's references resolve with pyatv's decoder rules (phase 0 capture)
- [x] `Crypto.Digest` / `Crypto.HMAC` accept SHA-512 on the Core (Core Nano, Dec 6, 2026)
- [x] `Timer.CallAfter(f, 0)` latency on the Core: about 10 µs per round trip (core probe 2)
- [x] Wall time for connect and pairing on the Core, run as tasks: connect ~0.4 s, pairing ~12.5 s (Core check v3, Core Nano, Dec 6, 2026)
- [ ] UdpSocket can send to the mDNS multicast address and receive the replies
- [ ] Which folder Lua can write files to on the Core
- [x] Licenses: plc MIT, TweetNaCl public domain, pyatv and srptools MIT (reference only). Credits in `NOTICE.md`. lua-bint is not used.

## Sources

- [pyatv documentation](https://postlund.github.io/pyatv/documentation/concepts/) and [supported features](https://postlund.github.io/pyatv/documentation/supported_features), the reference implementation for Companion
- [Q-SYS Crypto library](https://help.qsys.com/Content/Control_Scripting/Using_Lua_in_Q-Sys/Crypto.htm) and [Q-SYS extensions to Lua](https://help.qsys.com/content/Control_Scripting/Using_Lua_in_Q-Sys/Q-SYS_Extensions_to_Lua.htm)
- [q-sys-plugin-guide](https://github.com/q-sys-community/q-sys-plugin-guide)
- [Achkayem Solutions Q-SYS AppleTV IP control](https://vault.achkayem-solutions.com/vault/drivers/q-sys) and [apple-tv-open-control v1.0.0](https://github.com/rob-paprocki/apple-tv-open-control/releases/tag/v1.0.0)
- [RTI Apple TV IP Control driver](https://driverstore.rticontrol.com/driver/david-bowdler-apple-tv-control)
- Standards for the test vectors: [RFC 8439](https://www.rfc-editor.org/rfc/rfc8439) (ChaCha20-Poly1305), [RFC 7748](https://www.rfc-editor.org/rfc/rfc7748) (X25519), [RFC 8032](https://www.rfc-editor.org/rfc/rfc8032) (Ed25519), [RFC 5869](https://www.rfc-editor.org/rfc/rfc5869) (HKDF), [RFC 5054](https://www.rfc-editor.org/rfc/rfc5054) (SRP groups)
