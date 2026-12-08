-- End-to-end test: loads dist/AppleTV-IP.qplug in the fake Q-SYS environment
-- (real TCP/UDP via LuaSocket, simulated execution cap on every callback)
-- against tests/e2e/fake_atv.py. Run through tools/e2e.sh, which starts the
-- fake and passes its event log path, TCP port and DNS port.
--
--   lua5.3 tests/e2e/run.lua REPO_DIR FAKE_LOG MDNS_PORT

local repo, fake_log, mdns_port = arg[1], arg[2], tonumber(arg[3])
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
local function load_plugin(controls)
  local env = fake.env({ net = "real", properties = { ["Debug Output"] = "On", ["App Buttons"] = 50 },
    echo = os.getenv("E2E_VERBOSE") == "1" })
  env.Controls.DeviceName.String = "Fake ATV"
  env.Controls.IPAddress.String = "127.0.0.1"
  for k, v in pairs(controls or {}) do env.Controls[k].String = v end
  for _, name in ipairs({ "Controls", "Properties", "TcpSocket", "UdpSocket", "Timer" }) do
    _G[name] = env[name]
  end
  _G.print = env.print
  _G.APPLETV_TEST_MDNS_PORT = mdns_port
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

-------------------------------------------------------------- scenario 1
say("Scenario 1: pair with PIN 1111, connect, press Up and Select")
local env = load_plugin()
check("starts as Not paired", wait_status(env, "Not paired", 5), status(env))
env.trigger("Pair")
check("asks for the PIN", wait_status(env, "Pairing… enter the PIN shown on the TV", 10), status(env))
env.set("PIN", "1111")
local t0 = os.time()
check("pairs and connects", wait_status(env, "Connected", 180), status(env))
say(string.format("      pairing + connect took about %d s on this PC", os.time() - t0))
local creds = env.Controls.Credentials.String
check("credentials saved to the control", #creds > 100)
check("Connected LED on", env.Controls.Connected.Boolean == true)
env.press("Up"); env.release("Up")
env.press("Select"); env.release("Select")
env.run(function() return fake_events():find("HID 6 2") ~= nil end, 10)
local ev = fake_events()
check("fake Apple TV received Up press/release and Select press/release",
  ev:find("HID 1 1") and ev:find("HID 1 2") and ev:find("HID 6 1") and ev:find("HID 6 2"), ev)
check("fake verified our pairing and session signatures", ev:find("PAIRED") and ev:find("VERIFIED") and not ev:find("ERROR"), ev)

local C = env.Controls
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
check("volume level read from the Apple TV", env.run(function() return C.VolumeLevel.Value == 50 end, 5), tostring(C.VolumeLevel.Value))
env.trigger("SkipForward")
env.press("FastForward"); env.release("FastForward")
env.set_value("VolumeLevel", 30)
env.run(function() return fake_events():find("MCC 6 0.3") ~= nil end, 5)
ev = fake_events()
check("skip forward sends 10 s", ev:find("MCC 7 10.0") ~= nil, ev)
check("fast forward begins and ends", ev:find("MCC 8") ~= nil and ev:find("MCC 9") ~= nil)
check("volume fader sends the level", ev:find("MCC 6 0.3") ~= nil)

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

say(string.format("Largest timer callback: %d instructions (simulated cap %d)", max_callback, fake.CAP))
check("no callback near the cap", max_callback < 150000)
say(failures == 0 and "E2E PASSED" or ("E2E FAILED: " .. failures .. " check(s)"))
os.exit(failures == 0 and 0 or 1)
