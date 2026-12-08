# Now Playing over AirPlay 2 / MRP (1.3.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Now Playing page showing the app, title, artist, album, genre, play state, position, duration, repeat and shuffle, with a seek bar and transport buttons, read over AirPlay 2's MRP tunnel. With the **Now Playing** property on, Pair does two pairings (PIN 1 of 2 for Companion, PIN 2 of 2 for AirPlay).

**Architecture:** A second connection beside Companion, following pyatv 0.18.0 (`protocols/airplay/ap2_session.py`, `auth/hap.py`, `channels.py`, `auth/hap_session.py`, `support/rtsp.py`, `protocols/mrp/*`). The pieces:

- HTTP pairing on the AirPlay port (7000) uses the existing pairing module with raw TLV bodies.
- After pair-verify, the control connection is encrypted with HAP framing (`Control-Salt`).
- RTSP `SETUP` opens an event channel (answer its requests with 200).
- `RECORD`, then a second `SETUP` opens the MRP data stream channel (`DataStream-Salt` + seed).
- On the data stream: `DEVICE_INFO`, `SET_CONNECTION_STATE`, then `CLIENT_UPDATES_CONFIG`.
- `SET_STATE` and the related messages feed a player-state model ported from pyatv's `PlayerStateManager`.
- `POST /feedback` keeps the connection alive every 2 s.

All crypto and decoding runs as tasks on the existing worker.

**Tech Stack:** Lua 5.3 and the existing modules. pyatv's `.proto` files for field numbers. Python pyatv for vectors and the fake receiver.

**Spec:** the user-approved design in this conversation (two-step pairing behind a Now Playing property). The tvOS 27.2.1 AirPlay capture (Dec 7, 2026). pyatv 0.18.0 sources above.

## Global Constraints

- **HAP framing** on the control and both channel connections: plaintext in blocks of at most 1024 bytes. Each block is a 2-byte little-endian length (the AAD), then the ChaCha20-Poly1305 ciphertext and tag. The nonce is 4 zero bytes followed by the 8-byte little-endian counter (pyatv `Chacha20Cipher` with an 8-byte nonce). Each direction keeps its own counter from 0. This is the opposite layout to Companion.
- **Keys** come from the pair-verify shared secret by HKDF-SHA512:
  - control: salt `Control-Salt`, info `Control-Write-Encryption-Key` (out) and `Control-Read-Encryption-Key` (in)
  - events: salt `Events-Salt`, out = `Events-Read-Encryption-Key`, in = `Events-Write-Encryption-Key` (reversed, because the receiver opens that channel's logic)
  - data: salt `DataStream-Salt<seed decimal>`, out = `DataStream-Output-Encryption-Key`, in = `DataStream-Input-Encryption-Key`
- **HTTP pairing:**
  - `POST /pair-pin-start`, then `POST /pair-setup` (M1, M3, M5) and `POST /pair-verify` (M1, M3).
  - Headers: `User-Agent: AirPlay/320.20`, `Connection: keep-alive`, `X-Apple-HKP: 3`, `Content-Type: application/octet-stream`.
  - Bodies are raw TLV8.
  - The M5 name TLV is "The Q-SYS IP Plugin".
- **RTSP:**
  - Request URI `rtsp://<local ip>/<session id>`; protocol `RTSP/1.0`; `User-Agent: AirPlay/550.10`.
  - Headers `CSeq` (from 0), `DACP-ID` (64-bit hex), `Active-Remote` (32-bit decimal) and `Client-Instance` (= DACP-ID). Plist bodies go with `Content-Type: application/x-apple-binary-plist`.
  - First `SETUP` body: the keys as in the capture (`deviceID`, `isRemoteControlOnly` true, `macAddress`, `model` iPhone10,6, `name`, `osBuildVersion` 18G82, `osName` iPhone OS, `osVersion` 14.7.1, `sessionUUID`, `sourceVersion` 550.10, `timingProtocol` None). The reply gives `eventPort`.
  - Then `RECORD`.
  - Second `SETUP` body: `streams` = [{`controlType` 2, `channelID` UUID, `seed` (63-bit), `clientUUID` UUID, `type` 130, `wantsDedicatedSocket` true, `clientTypeUUID` "1910A70F-DBC0-4242-AF95-115DB30604E1"}]. The reply gives `streams[1].dataPort`.
  - Keep-alive: `POST /feedback` every 2 s.
- **Data stream frames:** a 32-byte big-endian header (size I4 including the header, a 12-byte type `sync` or `rply` padded with zeros, a 4-byte command `comm` or zeros, seqno I8, padding I4), then a bplist `{params = {data = <bytes>}}`. The bytes are protobuf messages, each prefixed with a varint length; one message starting with byte 0x08 has no prefix. Every incoming `sync` is answered with a `rply` carrying the same seqno and no payload. Outgoing sync seqno is a fixed random value in [2^32, 2^33).
- **MRP fields** (pyatv `.proto`):
  - ProtocolMessage: type 1, identifier 2, errorCode 4, uniqueIdentifier 85.
  - Message type → extension field: SEND_COMMAND 1→6, SET_STATE 4→9, DEVICE_INFO 15→20, CLIENT_UPDATES_CONFIG 16→21, SET_CONNECTION_STATE 38→42, SET_NOW_PLAYING_CLIENT 46→50, SET_NOW_PLAYING_PLAYER 47→51, REMOVE_CLIENT 53→57, REMOVE_PLAYER 54→58, UPDATE_CLIENT 55→59, UPDATE_CONTENT_ITEM 56→60, SET_DEFAULT_SUPPORTED_COMMANDS 72→75.
  - ContentItemMetadata: title 1, albumName 6, trackArtistName 7, duration 14, elapsedTime 35, genre 36, playbackRate 39 (float), seriesName 63, elapsedTimeTimestamp 74.
  - SetStateMessage: supportedCommands 2, playbackQueue 3 (location 1, contentItems 2: identifier 1, metadata 2), displayName 5, playbackState 6, playerPath 9 (client 2: bundleIdentifier 2, displayName 7; player 3: identifier 1).
  - CommandInfo: command 1, enabled 2, repeatMode 10, shuffleMode 11.
  - SendCommand: command 1, options 2 (playbackPosition 9).
  - Commands: TogglePlayPause 3, NextTrack 5, PreviousTrack 6, AdvanceShuffleMode 7, AdvanceRepeatMode 8, SeekToPlaybackPosition 45.
  - PlaybackState: 1 Playing, 2 Paused, 3 Stopped, 4 Interrupted, 5 Seeking. RepeatMode: 1 Off, 2 One, 3 All. ShuffleMode: 1 Off, 2 Albums, 3 Songs.
- **Position** = elapsedTime + playbackRate × (now − elapsedTimeTimestamp), where timestamps are seconds since 2001-01-01 (Unix − 978307200). The display updates every second.
- **Controls:**
  - Setup page: `AirPlayCredentials` (Text) and `NowPlayingConnected` (LED); pairing status shows "PIN 1 of 2" / "PIN 2 of 2".
  - Now Playing page: `NPApp`, `NPTitle`, `NPArtist`, `NPAlbum`, `NPGenre`, `NPState`, `NPPosition`, `NPDuration`, `NPRepeat`, `NPShuffle` (Text outputs); `NPProgress` (Knob 0–1000, drag to seek); `NPPlayPause`, `NPPrevious`, `NPNext`, `NPRepeatButton`, `NPShuffleButton` (Trigger).
- **Property** `Now Playing` (boolean, default false). Off: no AirPlay connection, no Now Playing page, pairing as before.
- AirPlay credentials are saved like Companion's, in `media/AppleTV-IP/<key>-airplay.txt`.
- Version 1.3.0.

## Review Focus

1. **Large `SET_STATE` messages** (Apple Music metadata is several KB) must decrypt and decode within the cap: per-block decrypt tasks, and protobuf skipping of large unknown fields (test with a 10 KB message).
2. **The AirPlay connection dropping while Companion stays up:** Now Playing shows disconnected and reconnects with backoff. The remote keeps working.
3. **No app playing yet, or an app with no metadata** (Netflix sends only a play state): fields are blank, not stale from the previous app.
4. **Seeking in an app that does not allow it:** the seek is dropped and logged.
5. **The Now Playing property on but no AirPlay credentials:** Status still shows Connected for Companion, and the Now Playing page reads "Pair to enable Now Playing".

---

### Task 1: protobuf codec
`src/codec/protobuf.lua`:
- `decode(bytes) -> fields | nil, err`, where `fields[n]` is a list of raw values (integers for varint, fixed32 and fixed64; strings for length-delimited)
- helpers `str`, `int`, `double`, `float`, `msg`, `all`
- encoder `pb.encode({ {n, kind, value}, ... })` for kinds varint, string, bytes, double, float, msg

Tests round-trip against pyatv's protobuf classes (vectors generated in `gen_vectors.py`), and include the captured message shapes.

### Task 2: HAP framing and data stream frames
`src/airplay/hap.lua`: `hap.new(out_key, in_key)`, with `:seal(plain) -> bytes` (split into 1024-byte blocks), `:receive_task(bytes) -> task` (plaintext so far), and `:push(bytes)` for buffering.
`src/airplay/datastream.lua`: `encode_sync(seqno, protobufs)`, `encode_reply(seqno)`, `reader()` returning frames `{type, command, seqno, payload}`, `protobufs(payload) -> {raw messages}`.

Tests:
- The captured data-channel frames: incoming counter 0 decrypts with key `34fba58f…` to a `rply` with a bplist payload; outgoing counter 1 with key `5bef85a5…` seals to `200022ad…ff9`.
- Encoding matches pyatv's `encode_message` and `encode_protobufs` (vectors).

### Task 3: MRP messages and the now-playing model
`src/airplay/mrp.lua`:
- builders `device_info(name, uid)`, `set_connection_state()`, `client_updates_config()`, `command(cmd, options)`
- `state.new()` with `:handle(raw_message) -> changed`, porting `PlayerStateManager`'s rules (active client and active player, default player, Paused counts only with metadata)
- `:now_playing() -> { app, title, artist, album, genre, state, duration, elapsed, timestamp, rate, repeat_mode, shuffle_mode, can = {seek, next, …} }`

Tests: feed the capture's messages, rebuilt with pyatv's protobuf classes, in capture order. After `SET_NOW_PLAYING_CLIENT` (Plex), now playing is "What It Takes" by Succession, Season 3, paused, duration 3527.84. After the Music player messages it is "Acid Pogo (feat. Sofiloud)".

### Task 4: AirPlay pairing and HTTP/RTSP
- `companion/pairing.lua` gains `{ airplay = true }`, which takes and returns raw TLV, and `v:derive(salt, out_info, in_info)`.
- `src/airplay/http.lua` formats requests and parses responses incrementally (`Content-Length`).
- `src/airplay/connection.lua`, the AirPlay session state machine:
  - pair-setup (`/pair-pin-start`, `/pair-setup` ×3)
  - pair-verify (`/pair-verify` ×2), then switch to HAP framing
  - `SETUP`, event channel, `RECORD`, `SETUP` streams, data channel
  - MRP startup, then feedback

  Its `env` takes the sockets and timer like the controller does.

### Task 5: controller, definition, fake receiver, E2E
- **Controller:**
  - Pair runs Companion pairing, then, if Now Playing is on, AirPlay pairing (second PIN).
  - The AirPlay connection starts after Companion is ready.
  - Updates the NP controls, runs the position timer, and handles seek and the transport buttons.
- **Definition:** the `Now Playing` property, the Now Playing page, and the AirPlay controls on Setup.
- **Fake receiver** in `tests/e2e/fake_atv.py`: an AirPlay HTTP/RTSP server on a second port, using pyatv's `airplay/server_auth.py` pieces and pyatv protobuf. It sends the capture's state for Music, and logs `NP COMMAND <n>` and `NP SEEK <pos>`.
- **E2E:**
  - two-step pairing (PIN 1111 twice)
  - the title appears
  - seek, next and play/pause reach the fake
  - dropping the AirPlay connection reconnects while the remote keys keep working
