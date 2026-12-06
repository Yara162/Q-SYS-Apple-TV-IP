# Pages, Remote Extras and App Buttons (1.1.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Split the plugin into Setup, Remote, Apps and About pages; add Volume Up/Down and Previous/Next; add 0–10 app buttons (a Designer property, default 8) that open apps on the Apple TV, pre-filled from its installed apps.

**Architecture:** A pure module `src/plugin/apps.lua` owns the app list, the slot assignments, pre-filling and their saved form. The controller fetches the list after connecting (`FetchLaunchableApplicationsEvent`), wires the slot controls, and sends `_launchApp` and `_mcc` requests through the existing session.

**Tech Stack:** Lua 5.3, the existing modules; tests as before (`lua5.3 tests/run.lua`, `tools/e2e.sh`).

**Spec:** the user-approved design in this conversation (Dec 6, 2026); `docs/BUILD_PLAN.md` ("Encrypted session and commands": `_launchApp`, `FetchLaunchableApplicationsEvent`, `_mcc`).

## Global Constraints

- Existing control names stay unchanged (Status, Connected, DeviceName, IPAddress, Pair, PIN, Unpair, Credentials, Up, Down, Left, Right, Select, Menu, Home, PlayPause), so v1.0 designs keep their pins.
- Slot controls follow the Hue plugin's naming: two-digit slot numbers, `App01Select` (Text, ComboBox style), `App01Launch` (Trigger button; Legend = app name), `App01Name` (Text output).
- Property `App Buttons`: integer, Min 0, Max 10, Value 8 (raised to 50 in 1.1.1). With 0 there is no Apps page.
- The dropdown's choices are `-` followed by the installed apps' names in alphabetical order. `-` keeps a slot blank, as in the Hue plugin.
- Pre-fill: a slot nobody has chosen for gets the next installed app from this priority list, then the rest in the Apple TV's order, skipping apps already in a slot: TV `com.apple.TVWatchList`, YouTube `com.google.ios.youtube`, Netflix `com.netflix.Netflix`, Plex `com.plexapp.plex`, Disney+ `com.disney.disneyplus`, Prime Video `com.amazon.aiv.AIVApp`, HBO Max `com.wbd.stream`, Hulu `com.hulu.plus`, Paramount+ `com.cbsvideo.app`, Peacock `com.peacocktv.peacock`, Music `com.apple.TVMusic`, Spotify `com.spotify.client`.
- Assignments are saved by bundle ID (so a renamed app keeps its slot) in `media/AppleTV-IP/<key>-apps.txt` as lines `01=<bundle id or ->`, and in the slot controls. File access failures only log.
- Remote extras: `VolumeUp` / `VolumeDown` are Momentary, HID 8 / 9. `Previous` / `Next` are Trigger, `_mcc` 4 / 3.
- Every callback stays under the simulated cap (the app list frame is about 3.5 KB).

## Review Focus

1. **App list arrives before or after the slot controls are restored from the file:** pre-filling must never overwrite a saved choice, including `-` (apps test).
2. **A saved app is no longer installed:** the slot keeps its bundle ID, shows the stored name or the bundle ID, and does nothing when pressed except log (apps test).
3. **Two apps with the same name:** the dropdown shows each as "Name (bundle id)" so both can be chosen (apps test).
4. **Launch pressed while not connected:** logged and ignored (controller test).
5. **App Buttons changed in Designer:** pages and controls follow the property; slots beyond the count are not created (definition test).

---

### Task 1: apps module

**Files:** Create `src/plugin/apps.lua`, `tests/test_apps.lua`

**Interfaces:**
- Produces: `apps.new(count)` -> `a`. Its methods:
  - `a:load(text)` parses the saved file
  - `a:save() -> text`
  - `a:set_list(list)`, where `list` is `{ {id, name}, ... }` in the Apple TV's order
  - `a:choices() -> { "-", names... }`
  - `a:select(slot, choice)` (a dropdown string) returns whether the slot changed
  - `a:slot(slot) -> { id, name }` (empty slot: `id == "-"` or nil; name `""`)
  - `a:prefill() -> changed`
  - `apps.PRIORITY` (the list above)

- [ ] **Step 1:** Tests:
  - Pre-filling with the capture's app list (TV, YouTube, Netflix, Plex, Disney+, Prime Video, HBO Max, Hulu installed) gives slots 1–8 in priority order.
  - A loaded `03=-` stays blank after pre-filling, and a loaded `02=com.plexapp.plex` stays Plex.
  - Duplicate names get the bundle ID appended in the choices.
  - A saved ID that is not in the list shows its ID and has no launch target name.
  - `save` round-trips through `load`.
- [ ] **Step 2:** Implement. Run. Commit: `feat(plugin): app slot assignments with pre-fill`.

### Task 2: definition (pages and controls)

**Files:** Modify `src/plugin/definition.lua`, `tests/test_definition.lua`

- [ ] **Step 1:** Tests:
  - Pages are `Setup, Remote, Apps, About` (no Apps page at 0).
  - Every control has one place across the pages.
  - `App Buttons = 10` creates App01..App10; `= 3` creates App01..App03 and no App04.
- [ ] **Step 2:** Implement. The Remote page holds the d-pad, OK, Menu, Home, Play/Pause, Volume Up/Down and Previous/Next. The Apps page has one row per slot (dropdown, launch button, name readout) and a `RefreshApps` trigger. Version 1.1.0. Run. Commit.

### Task 3: controller

**Files:** Modify `src/plugin/controller.lua`, `tests/test_controller.lua`, `tests/e2e/fake_atv.py`, `tests/e2e/run.lua`

- [ ] **Step 1:** Wire it up:
  - After the session is ready, request `FetchLaunchableApplicationsEvent`. Its `_c` (bundle ID → name, OPACK dict order) goes to `apps:set_list`, then `prefill`, then the slot controls and the saved file. `RefreshApps` repeats the request.
  - `AppNNLaunch` sends `_launchApp {_bundleID}`.
  - `AppNNSelect` handles the dropdown.
  - Volume keys send HID 8/9. Previous and Next send `_mcc` 4/3.
  - The slot count comes from `env.Properties["App Buttons"]`.
- [ ] **Step 2:** Controller unit test: launch while not connected is ignored.
- [ ] **Step 3:** E2E:
  - The fake answers `FetchLaunchableApplicationsEvent` with five apps, and prints `LAUNCH <id>` and `MCC <n>` lines.
  - The runner checks that slot 1 pre-fills to "TV", that pressing App01Launch makes the fake print `LAUNCH com.apple.TVWatchList`, and that Next gives `MCC 3` and Volume Up gives `HID 8 1`.
- [ ] **Step 4:** Run all tests and the E2E. Update `docs/SETUP.md` and the README. Commit, push and send the plugin.
