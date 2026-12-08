-- End-to-end test: loads dist/AppleTV-IP.qplug in the fake Q-SYS environment
-- (real TCP/UDP via LuaSocket, simulated execution cap on every callback)
-- against tests/e2e/fake_atv.py. Run through tools/e2e.sh, which starts the
-- fake and passes its event log path, TCP port and DNS port.
--
--   lua5.3 tests/e2e/run.lua REPO_DIR FAKE_LOG MDNS_PORT AIRPLAY_PORT

local repo, fake_log, mdns_port, airplay_port = arg[1], arg[2], tonumber(arg[3]), tonumber(arg[4])
package.path = repo .. "/tests/?.lua;" .. repo .. "/src/?.lua;" .. package.path
local fake = require("qsys.fake")

local failures, max_callback = 0, 0

-- The plugin's print goes to the fake environment; the runner writes here.
local function say(text) io.stdout:write(text, "\n"); io.stdout:flush() end

local function fake_events()
  local f = io.open(fake_log, "r")
  local s = f and f:read("a") or ""
  if f then f:close() end
  return s
end

local function check(name, cond, detail)
  say((cond and "PASS  " or "FAIL  ") .. name .. ((not cond and detail) and ("\n      " .. detail) or ""))
  if not cond then failures = failures + 1 end
end

-- Load the built plugin into a fresh fake environment.
local function load_plugin(controls, now_playing)
  local env = fake.env({ net = "real",
    properties = { ["Debug Output"] = "On", ["App Buttons"] = 50, ["Now Playing"] = now_playing == true },
    echo = os.getenv("E2E_VERBOSE") == "1" })
  env.Controls.DeviceName.String = "Fake ATV"
  env.Controls.IPAddress.String = "127.0.0.1"
  for k, v in pairs(controls or {}) do env.Controls[k].String = v end
  for _, name in ipairs({ "Controls", "Properties", "TcpSocket", "UdpSocket", "Timer" }) do
    _G[name] = env[name]
  end
  _G.print = env.print
  _G.APPLETV_TEST_MDNS_PORT = mdns_port
  _G.APPLETV_TEST_AIRPLAY_PORT = airplay_port
  -- Q-SYS's dir library (dir.create), emulated in the working directory.
  _G.dir = { create = function(path) os.execute("mkdir -p '" .. path .. "'") end }
  env.callback(function() dofile(repo .. "/dist/AppleTV-IP.qplug") end)
  return env
end

local function status(env) return env.Controls.Status.String end

function logged(env, pattern)
  for _, line in ipairs(env.log) do if line:find(pattern) then return true end end
  return false
end

local function wait_status(env, text, seconds)
  return env.run(function() return status(env) == text end, seconds)
end

local function finish(env)
  for _, s in ipairs(env.sockets) do pcall(function() s:Disconnect() end) end
  for _, u in ipairs(env.udps) do pcall(function() u:Close() end) end
  if env.max_callback > max_callback then max_callback = env.max_callback end
end

-- E2E_NP_ONLY=1 runs only the Now Playing scenarios (6 and 7).
local np_only = os.getenv("E2E_NP_ONLY") == "1"
local env, C, creds
if not np_only then
-------------------------------------------------------------- scenario 1
say("Scenario 1: pair with PIN 1111, connect, press Up and Select")
env = load_plugin()
check("starts as Not paired", wait_status(env, "Not paired", 5), status(env))
env.trigger("Pair")
check("asks for the PIN", wait_status(env, "Pairing… enter the PIN shown on the TV", 10), status(env))
env.set("PIN", "1111")
local t0 = os.time()
check("pairs and connects", wait_status(env, "Connected", 180), status(env))
say(string.format("      pairing + connect took about %d s on this PC", os.time() - t0))
creds = env.Controls.Credentials.String
check("credentials saved to the control", #creds > 100)
check("Connected LED on", env.Controls.Connected.Boolean == true)
env.press("Up"); env.release("Up")
env.press("Select"); env.release("Select")
env.run(function() return fake_events():find("HID 6 2") ~= nil end, 10)
local ev = fake_events()
check("fake Apple TV received Up press/release and Select press/release",
  ev:find("HID 1 1") and ev:find("HID 1 2") and ev:find("HID 6 1") and ev:find("HID 6 2"), ev)
check("fake verified our pairing and session signatures", ev:find("PAIRED") and ev:find("VERIFIED") and not ev:find("ERROR"), ev)

C = env.Controls
check("app slots pre-filled TV, YouTube, Plex",
  env.run(function() return C.App03Name.String ~= "" end, 10)
    and C.App01Name.String == "TV" and C.App02Name.String == "YouTube" and C.App03Name.String == "Plex",
  C.App01Name.String .. "," .. C.App02Name.String .. "," .. C.App03Name.String)
check("launch button legend is the app name", C.App01Launch.Legend == "TV")
check("dropdown lists '-' and the apps", C.App01Select.Choices[1] == "-" and #C.App01Select.Choices == 6)
env.trigger("App01Launch")
env.trigger("Next")
env.press("VolumeUp"); env.release("VolumeUp")
env.run(function() return fake_events():find("HID 8 2") ~= nil end, 10)
ev = fake_events()
check("App 1 opens TV", ev:find("LAUNCH com.apple.TVWatchList") ~= nil, ev)
check("Next sends media control 3", ev:find("MCC 3") ~= nil)
check("Volume Up sends HID 8", ev:find("HID 8 1") ~= nil and ev:find("HID 8 2") ~= nil)
env.set("App03Select", "Settings")
check("choosing an app in the dropdown updates the slot", C.App03Name.String == "Settings")

-- Playback controls and availability.
check("availability LEDs follow the Apple TV's flags",
  env.run(function() return C.AvailVolume.Boolean end, 5) and C.AvailPlay.Boolean and not C.AvailRewind.Boolean)
env.trigger("SkipForward")
env.press("FastForward"); env.release("FastForward")
env.run(function() return fake_events():find("MCC 9") ~= nil end, 5)
ev = fake_events()
check("skip forward sends 10 s", ev:find("MCC 7 10.0") ~= nil, ev)
check("fast forward begins and ends", ev:find("MCC 8") ~= nil and ev:find("MCC 9") ~= nil)

-- Keyboard: no text field, then a focused one.
env.trigger("KeyA")
check("a key with no text field active does nothing",
  env.run(function() return logged(env, "no text field") end, 5) and not C.KeyboardActive.Boolean)
local ff = io.open("focus-text", "w"); ff:write("1"); ff:close()
env.press("KeyShift")
env.trigger("KeyA")
env.release("KeyShift")
env.trigger("KeyB")
env.run(function() return fake_events():find("TEXT Ab") ~= nil end, 10)
check("Shift+A then B types Ab", fake_events():find("TEXT Ab") ~= nil and C.KeyboardText.String == "Ab", C.KeyboardText.String)
check("text field active LED on", C.KeyboardActive.Boolean == true)
env.trigger("KeyBackspace")
env.run(function() return fake_events():find("TEXT A\n") ~= nil end, 10)
check("Backspace removes one character", fake_events():find("TEXT A\n") ~= nil, C.KeyboardText.String)
env.set("KeyboardEntry", "café")
env.run(function() return fake_events():find("TEXT café") ~= nil end, 10)
check("Type & Enter replaces the text, including non-ASCII", fake_events():find("TEXT café") ~= nil, C.KeyboardText.String)
os.remove("focus-text")
finish(env)

-------------------------------------------------------------- scenario 2
say("Scenario 2: restart with saved credentials (from the file) and connect without pairing")
env = load_plugin() -- Credentials control empty: must come from media/AppleTV-IP/
check("connects from the credential file", wait_status(env, "Connected", 30), status(env))
check("credentials restored into the control", env.Controls.Credentials.String == creds)
check("app choices restored from the file, with names, before connecting",
  env.Controls.App03Name.String == "Settings" and env.Controls.App01Launch.Legend == "TV", env.Controls.App03Name.String)
finish(env)

-------------------------------------------------------------- scenario 3
say("Scenario 3: pairing with the wrong PIN")
env = load_plugin({ Credentials = creds })
wait_status(env, "Connected", 30)
env.trigger("Pair")
wait_status(env, "Pairing… enter the PIN shown on the TV", 10)
env.set("PIN", "0000")
check("reports Wrong PIN", wait_status(env, "Wrong PIN", 120), status(env))
check("old credentials kept", env.Controls.Credentials.String == creds)
finish(env)

-------------------------------------------------------------- scenario 4
say("Scenario 4: the Apple TV drops the connection after _sessionStart")
local f = io.open("drop-next", "w"); f:write("1"); f:close()
env = load_plugin({ Credentials = creds })
check("reports the dropped connection", env.run(function() return status(env):find("^Connection lost") ~= nil end, 30), status(env))
check("reconnects", wait_status(env, "Connected", 60), status(env))
check("fake saw the drop", fake_events():find("DROPPED") ~= nil)
finish(env)

-------------------------------------------------------------- scenario 5
say("Scenario 5: credentials for a different Apple TV key")
local bad = ("33"):rep(32) .. creds:sub(65)
env = load_plugin({ Credentials = bad })
check("reports Pair required", wait_status(env, "Pair required", 30), status(env))
finish(env)
end

-------------------------------------------------------------- scenario 6
say("Scenario 6: Now Playing on: two-step pairing, metadata, transport, seek, AirPlay drop")
local function count(pattern)
  local n = 0
  for _ in fake_events():gmatch(pattern) do n = n + 1 end
  return n
end
env = load_plugin(nil, true)
C = env.Controls
check("Now Playing reads 'Pair to enable Now Playing' before AirPlay pairing",
  env.run(function() return C.NPStatus.String == "Pair to enable Now Playing" end, 30)
    and (np_only or wait_status(env, "Connected", 30)), C.NPStatus.String .. " / " .. status(env))
env.trigger("Pair")
check("asks for PIN 1 of 2", wait_status(env, "Pairing… enter PIN 1 of 2 shown on the TV", 10), status(env))
env.set("PIN", "1111")
check("asks for PIN 2 of 2", wait_status(env, "Pairing… enter PIN 2 of 2 shown on the TV", 180), status(env))
env.set("PIN", "1111")
check("pairs both and connects", wait_status(env, "Connected", 180), status(env))
check("AirPlay credentials saved to the control", #C.AirPlayCredentials.String > 100)
local ap_creds = C.AirPlayCredentials.String
check("Now Playing connects", env.run(function() return C.NPStatus.String == "Connected" end, 60), C.NPStatus.String)
check("Now Playing LED on", C.NowPlayingConnected.Boolean == true)
check("title, artist, album, genre, app arrive",
  env.run(function() return C.NPTitle.String ~= "" end, 20)
    and C.NPTitle.String == "Acid Pogo (feat. Sofiloud)" and C.NPArtist.String == "Steve Aoki & Reinier Zonneveld"
    and C.NPAlbum.String == "Acid Pogo (feat. Sofiloud) - Single" and C.NPGenre.String == "Techno"
    and C.NPApp.String == "com.apple.TVMusic",
  table.concat({ C.NPTitle.String, C.NPArtist.String, C.NPAlbum.String, C.NPGenre.String, C.NPApp.String }, " | "))
check("state, duration, repeat, shuffle shown", C.NPState.String == "Playing" and C.NPDuration.String == "2:02"
  and C.NPRepeat.String == "Off" and C.NPShuffle.String == "Songs",
  table.concat({ C.NPState.String, C.NPDuration.String, C.NPRepeat.String, C.NPShuffle.String }, " | "))
local function seconds(text)
  local m, sec = text:match("^(%d+):(%d%d)$")
  return m and tonumber(m) * 60 + tonumber(sec) or -1
end
check("position advances from 0:12", env.run(function() return seconds(C.NPPosition.String) >= 14 end, 6)
  and C.NPProgress.Value > 100, C.NPPosition.String .. " " .. tostring(C.NPProgress.Value))
local ev6 = fake_events()
check("fake saw the AirPlay session set up", ev6:find("AP PAIRED") and ev6:find("AP VERIFIED") and ev6:find("AP RECORD")
  and ev6:find("AP EVENT OK") and ev6:find("AP DEVICE_INFO The Q%-SYS IP Plugin") and ev6:find("AP UPDATES")
  and not ev6:find("ERROR"), ev6)
check("feedback keeps the session alive", env.run(function() return fake_events():find("AP FEEDBACK") ~= nil end, 5))
env.trigger("NPNext")
check("Next reaches the Apple TV and the new title shows",
  env.run(function() return C.NPTitle.String == "Next Song" end, 10) and fake_events():find("NP COMMAND 5") ~= nil,
  C.NPTitle.String)
env.trigger("NPPlayPause")
check("Play/Pause toggles", env.run(function() return C.NPState.String == "Paused" end, 10)
  and fake_events():find("NP COMMAND 3") ~= nil, C.NPState.String)
env.set_value("NPProgress", 500)
check("dragging the seek bar seeks", env.run(function() return fake_events():find("NP SEEK 61.2") ~= nil end, 10),
  fake_events():match("NP SEEK [%d.]+") or "no seek")
env.trigger("NPRepeatButton")
env.trigger("NPShuffleButton")
check("Repeat and Shuffle step to All and Off", env.run(function()
  return fake_events():find("NP REPEAT 3") ~= nil and fake_events():find("NP SHUFFLE 1") ~= nil end, 10))
local f2 = io.open("drop-airplay", "w"); f2:write("1"); f2:close()
check("AirPlay drop is reported", env.run(function() return C.NPStatus.String:find("^Lost") ~= nil end, 15), C.NPStatus.String)
check("the remote stays connected", status(env) == "Connected", status(env))
local ups = count("HID 1 1")
env.press("Up"); env.release("Up")
check("remote keys still work during the drop", env.run(function() return count("HID 1 1") > ups end, 10))
check("Now Playing reconnects", env.run(function() return C.NPStatus.String == "Connected" end, 30)
  and env.run(function() return C.NPTitle.String ~= "" end, 10), C.NPStatus.String)
finish(env)

-------------------------------------------------------------- scenario 7
say("Scenario 7: restart with Now Playing on: both sets of credentials from the files")
env = load_plugin(nil, true)
C = env.Controls
check("connects", wait_status(env, "Connected", 30), status(env))
check("Now Playing connects from the AirPlay credential file",
  env.run(function() return C.NPStatus.String == "Connected" and C.NPTitle.String ~= "" end, 60), C.NPStatus.String)
check("AirPlay credentials restored into the control", C.AirPlayCredentials.String == ap_creds)
env.trigger("Unpair")
check("Unpair clears both", status(env) == "Not paired" and C.AirPlayCredentials.String == ""
  and C.NPStatus.String == "Pair to enable Now Playing" and C.NPTitle.String == "", C.NPStatus.String)
finish(env)

say(string.format("Largest timer callback: %d instructions (simulated cap %d)", max_callback, fake.CAP))
check("no callback near the cap", max_callback < 150000)
say(failures == 0 and "E2E PASSED" or ("E2E FAILED: " .. failures .. " check(s)"))
os.exit(failures == 0 and 0 or 1)
