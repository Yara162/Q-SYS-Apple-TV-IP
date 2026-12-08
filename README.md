# Q-SYS-Apple-TV-IP
A Q-SYS control plugin for Apple TV's over the network.  

See the [build plan](docs/BUILD_PLAN.md) for scope, protocol notes, the crypto layer and the phased roadmap, and the [setup guide](docs/SETUP.md) for commissioning each Apple TV.

## Install

Copy `dist/AppleTV-IP.qplug` to `Documents\QSC\Q-Sys Designer\Plugins` (or double-click it), restart Designer, then drag **Apple TV IP** from the **Smart Spaces WI** folder. Setup, pairing and the status messages are in [docs/SETUP.md](docs/SETUP.md).

## Status

Version 1.3.0: `dist/AppleTV-IP.qplug`. It finds an Apple TV on the network, pairs with the PIN shown on the TV, connects, and shows status (Setup page); sends the d-pad, OK, Menu, Home, Play/Pause, Previous, Next, skip ±10 s, rewind/fast-forward and volume steps, with available-control LEDs (Remote page); shows what is playing (app, title, artist, album, genre, state, position with a seek bar, repeat, shuffle) and controls it, read over AirPlay 2 like the iPhone does (Now Playing page, with the Now Playing property; pairing then asks for a second PIN); types into the Apple TV's text fields (Keyboard page); and opens apps from up to 50 buttons pre-filled from the apps installed on the Apple TV (Apps page). Setup and pairing steps are in [docs/SETUP.md](docs/SETUP.md).

## Tested On

| | |
|---|---|
| Q-SYS Core | Core Nano, firmware 10.5.2-2611.001 |
| Apple TV | Apple TV 4K (A2737, AppleTV14,1), tvOS 27.2.1 (24K157) |

Confirmed on that hardware with 1.1.1 (Dec 6–7, 2026): discovery by IP address, PIN pairing from the plugin (about 12 s), Pair and Unpair, the plugin listed on the Apple TV as "The Q-SYS IP Plugin", reconnecting after a redeploy (about 0.5 s) and after a Core reboot, every key on the Remote page, and opening apps from the Apps page, pre-filled from the installed apps. A 24-hour run held steady: Lua compute about 0.9 % and memory about 22 % for the whole design. 1.2.0's Keyboard page, skip and rewind/fast-forward were also confirmed on that hardware (Dec 8, 2026). 1.3.0's Now Playing page (two-step pairing, Apple Music metadata, position, play state, repeat and shuffle) was confirmed on that hardware the same day.

Not yet tried on hardware: discovery by name over multicast, the Apple TV rebooting or changing address mid-session, more than one Apple TV in a design, and other Apple TV models and tvOS versions.

Also covered by unit tests, an end-to-end test against a fake Apple TV built on pyatv's server-side code, and session tests against frames captured from that Apple TV.

Still to come: the robustness work in phase 7 of the build plan (Apple TV and Core reboots, address changes, a long soak test).

## Development

Run every test (needs only Lua 5.3):

```
lua5.3 tests/run.lua           # all tests
lua5.3 tests/run.lua opack     # only files whose name contains "opack"
SLOW=1 lua5.3 tests/run.lua    # include the slow X25519 iteration test
lua5.3 tests/bench.lua         # time each primitive
```

Build the plugin and run the end-to-end test (needs LuaSocket, `apt install lua-socket`, and the Python packages below plus `dnslib`):

```
tools/build_qplug.sh           # writes dist/AppleTV-IP.qplug
tools/e2e.sh                   # plugin vs. a fake Apple TV; set PYTHON to the venv's python
```

The expected values in `tests/vectors/` come from pyatv's own Python libraries. To regenerate them (needs Python 3 and a virtualenv):

```
pip install cryptography "srptools<2" pyatv==0.18.0
python3 tools/gen_vectors.py
python3 tools/gen_mrp_capture.py <atvremote --debug log>   # tests/vectors/mrp_capture.lua
```

`gen_mrp_capture.py` rebuilds the Now Playing messages of an `atvremote --debug` log and records pyatv's own state after each one. Such a log holds Apple account details: keep it out of the repository; the script keeps only the fields the plugin reads.

To check the code on a real Core, build `dist/core-check.lua` with `tools/build_core_check.sh` (it is also committed). Paste it into a Control Script component and run it: it checks each primitive against a known answer and prints a timing table to the debug output. Run it first under the simulated Core cap with `lua5.3 tools/sim_core.lua dist/core-check.lua`.

The Core stops a script after about 200,000 Lua instructions in one timer callback, so long computations are written as resumable tasks (`src/task.lua`); see "Core execution cap" in the build plan.

Source layout:

| Path | Holds |
| --- | --- |
| `src/crypto/` | SHA-512/HMAC, HKDF, ChaCha20-Poly1305, X25519, Ed25519, big integers, SRP |
| `src/codec/` | TLV8, OPACK, Companion frames, binary plists, protobuf |
| `src/net/`, `src/companion/` | mDNS discovery, pairing, encrypted session, credentials |
| `src/airplay/` | AirPlay 2 for Now Playing: HAP framing, HTTP/RTSP, data stream frames, MRP messages and the now-playing model, the session |
| `src/runtime/`, `src/plugin/` | Task worker, random bytes, plugin definition and controller |
| `src/vendor/plc/` | Vendored Pure Lua Crypto files (MIT) |
| `tests/` | Test runner, tests, generated vectors, benchmark, fake Q-SYS environment, end-to-end test |
| `tools/` | Vector generator, bundler, Core check |
| `dist/` | Built single-file scripts for the Core |



## License

MIT, copyright (c) 2026 YZ, SmartSpaces. Free to use, change and share, as long as the copyright notice and licence text stay with it. See [LICENSE](LICENSE). Third-party code and references are listed in [NOTICE.md](NOTICE.md).

Apple TV is a trademark of Apple Inc. This plugin is not made, endorsed or supported by Apple.
