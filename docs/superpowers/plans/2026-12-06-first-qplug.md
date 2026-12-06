# First Loadable Plugin Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `.qplug` that finds an Apple TV, pairs with a PIN typed into the plugin, connects over Companion, shows status, and sends d-pad, Select, Menu, Home and Play/Pause.

**Architecture:** Pure-Lua protocol modules (mDNS, pairing, encrypted session) with no Q-SYS calls, built from the existing `src/crypto` and `src/codec` tasks; a runtime controller that wires them to `TcpSocket`, `UdpSocket`, `Timer` and the plugin's controls; a build script that wraps everything into one `.qplug`. Every piece of heavy work runs as a task through one serial worker, at most `task.BUDGET` instructions per timer callback. An end-to-end test runs the built `.qplug` in a fake Q-SYS environment (LuaSocket + simulated execution cap) against a Python fake Apple TV built on pyatv's server-side pairing code.

**Tech Stack:** Lua 5.3; LuaSocket (tests only); Python 3 with pyatv 0.18.0, srptools 1.0.1 and dnslib (tests and vectors only).

**Spec:** `docs/BUILD_PLAN.md` (phases 3–6, "Pair-setup and pair-verify", "Encrypted session and commands", "Plugin architecture", "Core execution cap", "Phase 0 capture").

## Global Constraints

- Lua 5.3 only. Modules outside `src/plugin/` must not touch Q-SYS globals; they take I/O as callbacks.
- No coroutines anywhere in runtime code (the Core's instruction count never restarts for a coroutine). Long work is a task (`src/task.lua`) run by the worker, at most 100,000 instructions per timer callback.
- The Core caps each timer callback at about 200,000 Lua instructions. Any synchronous work in an event handler must stay under 50,000.
- Protocol values come from pyatv 0.18.0 and the tvOS 27.2.1 capture in `docs/BUILD_PLAN.md`: frame types 3/4/5/6/8; `_pwTy: 1` on pair-setup frames; `_auTy: 4` on PV_Start; startup sequence `_systemInfo`, `_touchStart`, `_sessionStart`, `TVRCSessionStart`, `_tiStart`, `_interest {_regEvents: ["_iMC"]}`; `_hidC` with `_hBtS` 1 (press) / 2 (release).
- Credentials use pyatv's string format, so a pyatv pairing can be pasted in: `hex(ltpk):hex(ltsk):hex(atv_id):hex(client_id)` (Apple TV public key, our Ed25519 seed, Apple TV identifier, our pairing ID).
- No Sleep button (`docs/SETUP.md`).
- Run everything with `lua5.3 tests/run.lua`. The end-to-end test needs Python and LuaSocket, so it is a separate command: `tools/e2e.sh`.

## Review Focus

1. **TCP data split across callbacks:** a frame can arrive in pieces, or several frames in one Data event. The session must give identical results either way (Task 4 pushes the capture frames one byte at a time).
2. **Apple TV drops the connection mid-pairing or mid-session:** status goes to a fault, the worker queue is cleared, and the controller reconnects with backoff. It must not hang or reuse old keys (Task 7 E2E: the fake closes the socket after `_sessionStart`).
3. **Wrong PIN:** pairing reports "Wrong PIN" from the M4 error or proof mismatch and returns to "Not paired". Credentials are not overwritten (Task 7 E2E).
4. **Button pressed while not connected:** ignored with a debug line. Never an error and never queued (Task 6 unit test).
5. **Credentials missing, malformed or revoked:** a malformed string shows "Credentials invalid". A pair-verify M4 error shows "Pair required". Neither crashes (Task 6 unit test, Task 7 E2E).

---

## File Structure

```
src/net/mdns.lua             DNS message build/parse; Companion service discovery results
src/companion/pairing.lua    Pair-setup and pair-verify message builders/handlers (tasks)
src/companion/session.lua    Encrypted E_OPACK channel: request/response by _x, events
src/companion/credentials.lua  Parse/format pyatv credential strings
src/runtime/worker.lua       Serial task queue driven by a timer function
src/runtime/random.lua       Secure random bytes (Crypto.GetRandomBytes, or injected)
src/plugin/definition.lua    PluginInfo, properties, controls, layout (Designer side)
src/plugin/controller.lua    Runtime state machine wiring sockets, controls and protocol
tools/build_qplug.sh         Bundles definition + runtime into dist/AppleTV-IP.qplug
tests/qsys/fake.lua          Fake Q-SYS environment for tests (Timer, TcpSocket, UdpSocket, Controls, Crypto)
tests/e2e/fake_atv.py        Fake Apple TV: Companion over TCP + mDNS responder
tests/e2e/run.lua            Loads the built .qplug in the fake environment and drives it
tools/e2e.sh                 Starts fake_atv.py and runs tests/e2e/run.lua
```

---

### Task 1: mDNS messages and discovery parsing

**Files:** Create `src/net/mdns.lua`, `tests/test_mdns.lua`, `tests/vectors/mdns.lua` (add `gen_mdns()` to `tools/gen_vectors.py`, using dnslib)

**Interfaces:**
- Produces: `mdns.SERVICE = "_companion-link._tcp.local"`; `mdns.query(id, names) -> bytes` (one PTR question per name, QTYPE 12, class IN; header flags 0); `mdns.parse(bytes) -> msg | nil, err` with `msg.id`, `msg.records` = array of `{name, type, ttl, data}`, where `data` is a string for PTR (target name), `{priority, weight, port, target}` for SRV, a dotted IPv4 string for A, and a `{key = value}` table for TXT; `mdns.services(msg) -> array of {name, port, host, ip, txt}` joining PTR to SRV to A by name (instance name without the service suffix in `name`).

- [ ] **Step 1:** `gen_mdns()` writes dnslib-built responses: one with PTR + SRV + TXT + A for "Living Room._companion-link._tcp.local" on port 49153 at 10.0.5.118, using name compression; one with two instances; one PTR only (no additionals). Record the expected `services()` result.
- [ ] **Step 2:** Tests:
  - `query(0x1234, {mdns.SERVICE})` equals the dnslib-encoded query.
  - Each vector parses to the expected services.
  - Truncated input, a compression pointer loop (`c0 0c` pointing at itself) and a pointer past the end all return `nil, err`.
- [ ] **Step 3:** Implement. Name decoding follows compression pointers with a limit of 20 jumps. Unknown record types are kept with raw `data`.
- [ ] **Step 4:** Run `lua5.3 tests/run.lua mdns`. Expected: PASS. Commit: `feat(net): mDNS query and response parsing`.

### Task 2: Credentials and random bytes

**Files:** Create `src/companion/credentials.lua`, `src/runtime/random.lua`, `tests/test_credentials.lua`

**Interfaces:**
- Produces: `credentials.parse(s) -> {ltpk, ltsk, atv_id, client_id} | nil, err` (binary strings; ltpk and ltsk must be 32 bytes); `credentials.format(c) -> string`; `random.bytes(n) -> string` (uses `Crypto.GetRandomBytes(n)`, accepting a binary result of length n or a hex result of length 2n, else `error`); `random.set_source(fn)` for tests.

- [ ] **Step 1:** Tests:
  - The pyatv string from the plan's capture format round-trips. Use a made-up value, not the user's.
  - Whitespace is trimmed.
  - Wrong field count, odd hex and a 31-byte ltpk are each rejected with a message.
  - `random.bytes` with a fake returning hex gets unhexed. A fake returning 3 bytes for n = 4 raises an error.
- [ ] **Step 2:** Implement. Run. Commit: `feat(companion): credential strings and random source`.

### Task 3: Pairing (pair-setup and pair-verify)

**Files:** Create `src/companion/pairing.lua`, `tests/test_pairing.lua`

**Interfaces:**
- Consumes: `srp.client_task`, `client:process_task`, `client:verify_server`, `ed25519.*_task`, `x25519.*_task`, `hkdf.key`, `aead.seal/open`, `aead.label_nonce`, `tlv8`, `opack`, `frame.header`, `random.bytes`.
- Produces:
  - `pairing.setup()` -> `s`. Its methods:
    - `s:m1() -> frame_bytes` (PS_Start; `{_pd = tlv{0:"\0", 6:"\1"}, _pwTy = 1}`)
    - `s:on_m2(opack_msg) -> true | nil, err` (stores salt and B)
    - `s:m3_task(pin) -> task` (result: frame bytes)
    - `s:on_m4(msg) -> true | nil, "Wrong PIN"`
    - `s:m5_task() -> task` (result: frame bytes)
    - `s:m6_task(msg) -> task` (result: credentials table, or false with `s.err`)
  - `pairing.verify(creds)` -> `v`. Its methods:
    - `v:m1_task() -> task` (frame bytes; PV_Start with `{_pd = tlv{6:"\1", 3:pub}, _auTy = 4}`)
    - `v:m2_task(msg) -> task` (frame bytes for M3, or false with `v.err`)
    - `v:on_m4(msg) -> true | nil, err`
    - `v:keys() -> out_key, in_key`
  - Every outgoing pairing message also carries `_x`, an integer counter starting at a random 16-bit value, as pyatv does.
  - Errors: a TLV Error item maps to "Wrong PIN" in setup M4 and to "Pair required" in verify M4.

- [ ] **Step 1:** Tests, using a Lua-side fake accessory that makes no network calls. Build server responses from this repo's own primitives where the server side needs only verification. Otherwise check message structure:
  - M1 bytes decode to the right TLV.
  - M3 contains A and M1 that match `srp.client` for the same `a` (inject `random.set_source` with fixed bytes).
  - A setup M4 carrying an Error TLV gives "Wrong PIN".
  - Verify M2 with a bad signature gives `false` and `v.err == "Apple TV signature invalid"`.
  - Every task passes `t.capped`.
- [ ] **Step 2:** Implement, following the build plan's step lists exactly, including the 0x11 name TLV (display name "The Q-SYS IP Plugin", added in 1.0.1). Also do the two checks pyatv skips: verify the Apple TV's M4 proof (`client:verify_server`) and its M6 signature.
- [ ] **Step 3:** Run. Commit: `feat(companion): pair-setup and pair-verify as tasks`.

### Task 4: Encrypted session

**Files:** Create `src/companion/session.lua`, `tests/test_session.lua`

**Interfaces:**
- Consumes: `aead.seal/open` and their tasks, `aead.counter_nonce`, `frame`, `opack`.
- Produces: `session.new(out_key, in_key, write)` -> `s`, where `write(bytes)` sends to the socket. Its methods:
  - `s:request(name, content, on_reply)` — sends `{_i, _t = 2, _c, _x}`; `on_reply(msg)` receives the response, or `nil, err` when the response carries `_em`.
  - `s:event(name, content)` — `_t = 1`.
  - `s:on_event(name, fn)`.
  - `s:receive_task(frame_type, header, payload) -> task`, which decrypts, decodes and dispatches.
  - `s:pending() -> count`.
- `_x` starts at a random 16-bit value and increases by one. Outgoing messages are sealed synchronously (key-press frames are about 50 bytes), and their nonce counters increase in send order. Incoming frames must be processed in arrival order: the caller runs `receive_task` through the serial worker.

- [ ] **Step 1:** Tests:
  - **Real-device vectors** from the tvOS 27.2.1 capture with the innocuous plaintexts only: input key `e4374cbadb09a775ba06b76c46feaf0939af68a5bebb1774e5c37d72127f94d3`, output key `bdff5e6573b96c8b549c515a1a14b923b522abb8144472733ca5317a8d54b810`.
    - Outgoing counter 1 (`_touchStart`) seals to header `0800004d` plus the captured ciphertext.
    - Incoming counter 1 (`080000285b4ced…1820`) opens to `{_x = 35620, _rT = 0, _c = {_i = 1}, _t = 3}`.
    - These vectors pin the nonce layout, key directions and AAD against real hardware.
  - A request's reply callback fires once with the decoded message. A reply with `_em` passes `nil, "<message>"`. An `_iMC` event reaches `on_event`.
  - Frames pushed byte by byte through `frame.reader` give the same results.
- [ ] **Step 2:** Implement. Run. Commit: `feat(companion): encrypted session with request/response`.

### Task 5: Serial worker

**Files:** Create `src/runtime/worker.lua`, `tests/test_worker.lua`

**Interfaces:**
- Produces: `worker.new(schedule)` -> `w`, where `schedule(fn)` calls `fn` on a later timer callback (`Timer.CallAfter(fn, 0)` at runtime). Its methods:
  - `w:submit(task, on_done, on_error)` — runs tasks strictly in submission order, one `task:run(BUDGET)` per callback.
  - `w:clear()` — drops queued and running tasks; their callbacks never fire.
  - `w:busy() -> boolean`.

- [ ] **Step 1:** Tests with a fake schedule queue:
  - Three tasks finish in order.
  - A task that raises calls `on_error` and the queue continues.
  - `clear()` during a run stops everything.
  - Each callback runs at most one budget (check with `t.CAP` hook counting).
- [ ] **Step 2:** Implement. Run. Commit: `feat(runtime): serial task worker`.

### Task 6: Plugin definition, controller and build

**Files:** Create `src/plugin/definition.lua`, `src/plugin/controller.lua`, `tools/build_qplug.sh`, `tests/qsys/fake.lua`, `tests/test_controller.lua`

**Interfaces:**
- Controls (names exact):
  - `Status` (Indicator, Status)
  - `DeviceName` (Text): mDNS instance name to find; blank means the first Apple TV found
  - `IPAddress` (Text): blank means discover by multicast; else unicast mDNS query to that IP
  - `Pair` (Button, Trigger)
  - `PIN` (Text)
  - `Unpair` (Button, Trigger)
  - `Credentials` (Text)
  - `Connected` (Indicator, Led)
  - `Up`, `Down`, `Left`, `Right`, `Select`, `Menu`, `Home`, `PlayPause` (Button, Momentary)
- Properties: `Debug Output` (enum `Off`/`On`).
- Status values: 0 OK "Connected"; 5 Initializing "Discovering…", "Connecting…", "Pairing… enter PIN", "Pairing… working"; 1 Compromised "Not paired", "Credentials invalid", "Pair required"; 2 Fault "Wrong PIN", "Connection lost, retrying in Ns"; 3 Not Present "Apple TV not found".
- Controller: `controller.start(env)` where `env` holds `Controls`, `TcpSocket`, `UdpSocket`, `Timer`, `print`, `io` and `dir`, so tests inject fakes. States: `discovering` → `connecting` → `verifying` → `ready`, with `pairing` as a side path.
  - Reconnect after 2, 4, 8, then every 30 s.
  - `TcpSocket.ReconnectTimeout = 0`: the controller decides when to reconnect.
  - Credentials load from the `Credentials` control first, then from file `media/AppleTV-IP/<key>.txt`, where key is the sanitized device name or IP. They save to both after pairing.
  - File access is wrapped in `pcall`; a failure only prints a debug line.
- Momentary buttons: press sends `_hidC {_hBtS = 1, _hidC = code}`, release sends `_hBtS = 2`. Codes: Up 1, Down 2, Left 3, Right 4, Menu 5, Select 6, Home 7, PlayPause 14. Ignored with a debug line when not `ready`.
- Build: `tools/build_qplug.sh` writes `dist/AppleTV-IP.qplug` as `definition.lua` + `if Controls then` + bundle(all `src/` runtime modules) + `controller.start({...Q-SYS globals...})` + `end`.

- [ ] **Step 1:** Write `tests/qsys/fake.lua`:
  - fake `Controls` objects with `.String`, `.Value`, `.Boolean` and `.EventHandler`, plus a `press(name)`/`release(name)` helper
  - a fake `Timer.CallAfter` queue with a `run_until(cond, max_callbacks)` loop that applies the simulated 200,000-instruction cap to every callback
  - fake `TcpSocket` and `UdpSocket` that tests drive by hand (unit tests), or over LuaSocket (E2E)
- [ ] **Step 2:** Controller unit tests with hand-driven fakes:
  - A button press while not connected sends nothing.
  - A malformed `Credentials` string shows "Credentials invalid".
  - An mDNS reply leads to `TcpSocket:Connect(ip, port)`.
  - A closed socket leads to "Connection lost, retrying in 2s" and a reconnect after the timer.
- [ ] **Step 3:** Implement the definition, controller and build script. Build, and check that `dist/AppleTV-IP.qplug` loads in plain Lua with `Controls` nil (Designer side: the definition functions return tables).
- [ ] **Step 4:** Run. Commit: `feat(plugin): controls, controller and .qplug build`.

### Task 7: End-to-end against a fake Apple TV

**Files:** Create `tests/e2e/fake_atv.py`, `tests/e2e/run.lua`, `tools/e2e.sh`

**Interfaces:**
- `fake_atv.py --port P --mdns-port M --pin 1111 [--drop-after NAME]` is a Companion server built on pyatv's `CompanionServerAuth`. It adds checks that pyatv omits: it verifies the client's M5 signature and its pair-verify M3 signature. It answers `_systemInfo`, `_touchStart`, `_sessionStart`, `TVRCSessionStart` and `_tiStart` like the capture, records every `_hidC`, and runs a minimal unicast DNS responder on 127.0.0.1:M for `_companion-link._tcp.local`. It prints `HID <code> <state>` lines.
- The controller's mDNS port is configurable through `env.mdns_port` (default 5353) so the E2E can use M.

- [ ] **Step 1:** Write the fake and the runner. The runner loads `dist/AppleTV-IP.qplug` with the LuaSocket-backed fakes, sets `IPAddress = 127.0.0.1`, and walks through these scenarios:
  1. Press Pair, enter PIN `1111`, wait for "Connected"; press and release Up and Select; the fake reports `HID 1 1`, `HID 1 2`, `HID 6 1`, `HID 6 2`.
  2. Restart the plugin with the saved Credentials and connect without pairing.
  3. Pair with the wrong PIN `0000`: status "Wrong PIN", Credentials unchanged.
  4. `--drop-after _sessionStart`: status shows the retry, then it reconnects and returns to "Connected".
  5. Credentials with a wrong ltpk: "Pair required".
- [ ] **Step 2:** Run `tools/e2e.sh`. Expected: all scenarios pass, and no callback exceeds the simulated cap. Commit: `test(e2e): plugin against a fake Apple TV`.

### Task 8: Docs and hand-off

**Files:** Modify `docs/SETUP.md` (pairing steps), `README.md` (status, build and E2E commands), `docs/BUILD_PLAN.md` (phase progress)

- [ ] **Step 1:** Write the pairing steps for the setup guide: drop in the plugin, set DeviceName or IPAddress, press Pair, type the PIN shown on the TV into PIN, and wait about 15 s. Note that a pyatv credential string can be pasted into Credentials instead.
- [ ] **Step 2:** Run all tests and the E2E. Commit and push. Send `dist/AppleTV-IP.qplug` to the user for a hardware test.
