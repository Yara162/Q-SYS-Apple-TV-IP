# Keyboard, Playback Controls and Field Fixes (1.2.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a Keyboard page that types into the Apple TV's active text field; add the Companion playback controls (skip ±10 s, rewind and fast-forward, a volume fader, availability LEDs); make Device name useful when an IP is set; take the App name readout off the panel.

**Architecture:** A binary plist codec (`src/codec/bplist.lua`), byte-compatible with Python's `plistlib`, builds and reads the NSKeyedArchiver payloads pyatv uses for text input (RTI). `src/companion/keyboard.lua` turns keyboard intents into `_tiStop`/`_tiStart`/`_tiC` exchanges. The controller wires the new controls and serializes keyboard operations.

**Tech Stack:** Lua 5.3 and the existing modules; Python `plistlib` and pyatv for vectors and the fake Apple TV.

**Spec:** the user-approved list in this conversation (Dec 8, 2026); pyatv 0.18.0 `protocols/companion/api.py` (`text_input_command`, `_mcc` commands), `keyed_archiver.py`, `plist_payloads/rti_text_operations.py`, and `MediaControlFlags` in `protocols/companion/__init__.py`.

## Global Constraints

- Existing control names and pins stay unchanged.
- **Text input** follows pyatv. Each operation does `_tiStop`, then `_tiStart`; the reply's `_c._tiD` is an archive whose `$top.sessionUUID` is the session bytes and whose `$top.documentState.docSt.contextBeforeInput` is the current text. Then it sends events `_tiC {_tiV = 1, _tiD = <payload>}` built from pyatv's two templates (clear, and insert text). Backspace is a clear followed by inserting the text minus its last UTF-8 character. If `_tiStart` returns no `_tiD`, no text field is active: the operation is dropped and KeyboardActive is off.
- **Focus events** `_tiStarted` (with `_tiD`) and `_tiStopped` drive `KeyboardActive` and `KeyboardText`.
- **Media control (`_mcc`):** 7 SkipBy with `_skpS = ±10.0`; 8/9 FastForward begin/end; 10/11 Rewind begin/end; 5 GetVolume (`_c._vol` from 0 to 1); 6 SetVolume `{_vol}`.
- **Availability flags** come from `_iMC` `_mcF`: Play 0x1, Pause 0x2, Next 0x4, Previous 0x8, FastForward 0x10, Rewind 0x20, Volume 0x100, SkipForward 0x200, SkipBackward 0x400.
- **Volume fader** sends at most one SetVolume per 150 ms while dragged, always the latest value. The fader reads the level on connect and after each `_iMC` that has the Volume flag.
- **Discovery:** with an IP set, the first reply from that IP is accepted whatever its name, and its reported name is shown in Device name. With no IP, Device name is matched as before.
- **Storage key:** IP first, then name. Unchanged for existing installs, whose key is their IP.
- `AppNNName` stays a pin (output) with no place on the panel.
- New controls:
  - Remote page: `SkipBack`, `SkipForward` (Trigger); `Rewind`, `FastForward` (Momentary); `VolumeLevel` (Knob, 0–100); `AvailPlay`, `AvailPause`, `AvailNext`, `AvailPrevious`, `AvailFastForward`, `AvailRewind`, `AvailVolume`, `AvailSkipForward`, `AvailSkipBackward` (LED).
  - Keyboard page: `KeyboardActive` (LED), `KeyboardText` (Text output), `KeyboardEntry` (Text; Enter replaces the field's text), `KeyA`..`KeyZ`, `Key0`..`Key9`, `KeySpace`, `KeyDot`, `KeyDash`, `KeyUnderscore`, `KeyAt` (Trigger), `KeyShift` (Toggle; upper-case letters), `KeyBackspace`, `KeyClear` (Trigger).
- Version 1.2.0.

## Review Focus

1. **Keys pressed faster than the Apple TV answers:** keyboard operations queue and run in order. None are lost or interleaved (controller test with a fake session).
2. **A key pressed with no text field active:** it does nothing, logs once, and KeyboardActive is off (E2E).
3. **Non-ASCII text, such as "café":** UTF-16 in the plist; round-trips through the codec and the fake Apple TV (bplist test, E2E).
4. **Volume on an Apple TV without volume control:** the AvailVolume LED is off and fader moves are ignored with a log line (controller test).
5. **IP set and a wrong Device name:** it still connects, and Device name shows the real name (controller test).

---

### Task 1: binary plist codec
Files: `src/codec/bplist.lua`, `tests/test_bplist.lua`, `tests/vectors/bplist.lua` (`gen_bplist()`). Interface:
- `bplist.decode(bytes) -> value | nil, err`
- `bplist.encode(value) -> bytes`, plistlib-compatible: object uniquing of scalars, depth-first flattening with dictionary keys before values, minimal int, ref and offset sizes, ASCII or UTF-16BE strings
- markers: `bplist.uid(n)`, `bplist.data(s)`, `bplist.dict(pairs)` (ordered), `bplist.array(t)`
- `bplist.archive_get(value, path)` (pyatv's `read_archive_properties`)

Tests:
- Encoding pyatv's clear and insert payloads (session `00..0f`, texts "abc" and "café ☕") gives exactly the plistlib bytes.
- A plistlib-built input archive decodes and yields the session bytes and current text.
- Truncated input and an offset past the end are rejected.

### Task 2: keyboard protocol
Files: `src/companion/keyboard.lua`, `tests/test_keyboard.lua`. Interface:
- `keyboard.clear_payload(session_uuid)` and `keyboard.insert_payload(session_uuid, text) -> bytes` (the templates)
- `keyboard.read_state(tiD_bytes) -> session_uuid, text | nil`
- `keyboard.drop_last_char(text) -> text` (UTF-8 aware)
- `keyboard.run(session, op, arg, done)`, where `op` is `append`, `set`, `clear` or `backspace`; it performs the exchange and calls `done(text | nil, err)`

### Task 3: controller, definition, fake and E2E
- The controller wires everything in the constraints above. Keyboard operations queue one at a time.
- The definition adds the controls and pages: Setup, Remote, Keyboard, Apps, About.
- The fake Apple TV tracks a text field: `_tiStart` returns an archive with the current text when a field is "focused" (`focus-text` file present, like `drop-next`). It applies `_tiC` payloads, prints `TEXT <current>`, answers `_mcc` 5 with `_vol 0.5`, and prints `MCC <n> <args>`.
- E2E: typing "Ab" with Shift shows `TEXT Ab`; Backspace shows `TEXT A`; KeyboardEntry "café" shows `TEXT café`; SkipForward shows `MCC 7 10.0`; FastForward press/release shows `MCC 8` then `MCC 9`; the fader shows `MCC 6`; AvailVolume follows the `_iMC` flags.
- Docs, build, commit, push, and send the plugin.
