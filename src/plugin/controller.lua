-- Runtime controller for the Apple TV IP plugin: wires discovery, pairing,
-- pair-verify and the encrypted session to Q-SYS sockets, timers and the
-- plugin's controls.
--
--   controller.start(env)
--
-- env holds the Q-SYS globals (Controls, Properties, TcpSocket, UdpSocket,
-- Timer, print, io, dir, os), so tests can pass fakes; env.mdns_port
-- overrides the mDNS port (default 5353) for tests.
--
-- States: idle -> discovering -> connecting -> verifying -> starting -> ready.
-- Pairing is a separate path (pair_*), started by the Pair button.
-- All heavy work runs as tasks on one serial worker; event handlers only do
-- small, bounded work (the Core stops a callback after ~200,000 instructions).

local task = require("task")
local worker_mod = require("runtime.worker")
local random = require("runtime.random")
local mdns = require("net.mdns")
local frame = require("codec.frame")
local opack = require("codec.opack")
local pairing = require("companion.pairing")
local session_mod = require("companion.session")
local credentials = require("companion.credentials")
local tlv8 = require("codec.tlv8")
local apps_mod = require("plugin.apps")
local keyboard = require("companion.keyboard")
local nowplaying = require("plugin.nowplaying")

local M = {}

M.STATUS = { OK = 0, COMPROMISED = 1, FAULT = 2, NOT_PRESENT = 3, MISSING = 4, INITIALIZING = 5 }

M.HID = { Up = 1, Down = 2, Left = 3, Right = 4, Menu = 5, Select = 6, Home = 7, PlayPause = 14,
  VolumeUp = 8, VolumeDown = 9 }

-- Media control (_mcc) commands for the track buttons.
M.MCC = { Previous = 4, Next = 3 }

-- _mcc commands held down: begin on press, end on release.
M.MCC_HOLD = { FastForward = { 8, 9 }, Rewind = { 10, 11 } }

-- Media control flags from _iMC (pyatv MediaControlFlags), one LED each.
M.FLAGS = { AvailPlay = 0x1, AvailPause = 0x2, AvailNext = 0x4, AvailPrevious = 0x8,
  AvailFastForward = 0x10, AvailRewind = 0x20, AvailVolume = 0x100,
  AvailSkipForward = 0x200, AvailSkipBackward = 0x400 }

local SKIP_SECONDS = 10.0

-- Keyboard keys: control name -> character (letters follow KeyShift).
M.KEYS = { KeySpace = " ", KeyDot = ".", KeyDash = "-", KeyUnderscore = "_", KeyAt = "@" }
for c = string.byte("A"), string.byte("Z") do M.KEYS["Key" .. string.char(c)] = string.char(c):lower() end
for d = 0, 9 do M.KEYS["Key" .. d] = tostring(d) end

local function app_key(i, field) return string.format("App%02d%s", i, field) end

local BACKOFF = { 2, 4, 8, 30 }
local DISCOVERY_TRIES = 4
local DISCOVERY_INTERVAL = 1.5
local NOT_FOUND_RETRY = 15
local REQUEST_TIMEOUT = 10

function M.start(env)
  local C = env.Controls
  local S = M.STATUS
  local mdns_port = env.mdns_port or 5353

  local self = {
    state = "idle",
    attempt = 0,
    generation = 0, -- bumps on every (re)connect; stale callbacks check it
  }

  local function debug_on()
    local p = env.Properties and env.Properties["Debug Output"]
    return p and p.Value == "On"
  end

  local function log(msg)
    if debug_on() then env.print("[AppleTV] " .. msg) end
  end

  local function status(value, text)
    C.Status.Value = value
    C.Status.String = text
    if value ~= S.OK then C.Connected.Boolean = false; C.Connected.Value = 0 end
    log("status: " .. text)
  end

  local worker = worker_mod.new(function(fn) env.Timer.CallAfter(fn, 0) end)

  ------------------------------------------------------------ credentials

  -- IP first: with an IP set, Device name only shows the name the Apple TV
  -- reports, and changing it must not move the saved credentials.
  local function storage_key()
    local k = C.IPAddress.String ~= "" and C.IPAddress.String or C.DeviceName.String
    k = (k ~= "" and k or "default"):gsub("[^%w%-_]", "_")
    return k
  end

  local function storage_path() return "media/AppleTV-IP/" .. storage_key() .. ".txt" end

  local function read_file(path)
    if not env.io then return nil end
    local ok, result = pcall(function()
      local f = env.io.open(path, "r")
      if not f then return nil end
      local s = f:read("a")
      f:close()
      return s
    end)
    if ok then return result end
    log("file read failed (" .. path .. "): " .. tostring(result))
  end

  local function load_file() return read_file(storage_path()) end

  local function write_file(path, text)
    if not env.io then return end
    local ok, err = pcall(function()
      if env.dir and env.dir.create then pcall(env.dir.create, "media/AppleTV-IP") end
      local f = assert(env.io.open(path, "w"))
      f:write(text)
      f:close()
    end)
    if not ok then log("file write failed (" .. path .. "): " .. tostring(err)) end
  end

  local function save(creds)
    local s = creds and credentials.format(creds) or ""
    C.Credentials.String = s
    if not env.io then return end
    local ok, err = pcall(function()
      if env.dir and env.dir.create then pcall(env.dir.create, "media/AppleTV-IP") end
      if s == "" then
        if env.os and env.os.remove then pcall(env.os.remove, storage_path()) end
        return
      end
      local f = assert(env.io.open(storage_path(), "w"))
      f:write(s)
      f:close()
    end)
    log(ok and ("credentials saved to " .. storage_path()) or ("credential file write failed: " .. tostring(err)))
  end

  -- The current credentials, from the control or else the file; or nil, reason.
  local function current_credentials()
    local s = C.Credentials.String
    if s == "" then
      s = load_file() or ""
      if s ~= "" then C.Credentials.String = s end
    end
    if s == "" then return nil, "Not paired" end
    local creds = credentials.parse(s)
    if not creds then return nil, "Credentials invalid" end
    return creds
  end

  ------------------------------------------------------------ connection

  local sock, reader, udp
  local session, setup, verify
  local found -- {ip, port, name}: the Apple TV discovery found

  -- Now Playing over AirPlay (only with the Now Playing property on).
  local np = nowplaying.new({
    env = env, Controls = C, log = log, storage_key = storage_key,
    read_file = read_file, write_file = write_file,
    remove_file = function(path) if env.os and env.os.remove then pcall(env.os.remove, path) end end,
    target = function() return found end,
    ready = function() return self.state == "ready" end,
  })

  local function after(delay, fn)
    local g = self.generation
    env.Timer.CallAfter(function()
      if g == self.generation then fn() end
    end, delay)
  end

  -- Q-SYS rejects nil for socket callbacks ("function expected"), so a
  -- closed socket gets a handler that ignores everything.
  local function ignore() end

  local function close_socket()
    if sock then
      local old = sock
      sock = nil
      pcall(function() old.EventHandler = ignore end)
      pcall(function() old:Disconnect() end)
    end
  end

  local function reset()
    self.generation = self.generation + 1
    worker:clear()
    close_socket()
    session, setup, verify = nil, nil, nil
    if self.clear_feedback then self.clear_feedback() end
    np:stop()
  end

  local function write(bytes)
    if sock then
      local ok, err = pcall(function() sock:Write(bytes) end)
      if not ok then log("write failed: " .. tostring(err)) end
    end
  end

  local schedule_retry -- forward

  local function fail(reason, retry)
    log("failure: " .. reason)
    reset()
    self.state = "idle"
    if retry then
      schedule_retry(reason)
    end
  end

  ------------------------------------------------------------ discovery

  local function on_mdns(_, packet)
    if self.state ~= "discovering" then return end
    local msg = mdns.parse(packet.Data)
    if not msg then return end
    local by_ip = C.IPAddress.String ~= ""
    local want = C.DeviceName.String:lower()
    for _, svc in ipairs(mdns.services(msg)) do
      local ip = svc.ip or packet.Address
      -- With an IP set, the Apple TV at that address is the one, whatever
      -- its name; without one, Device name picks it (blank: the first).
      local match
      if by_ip then
        match = ip == C.IPAddress.String or packet.Address == C.IPAddress.String
      else
        match = want == "" or svc.name:lower() == want
      end
      if match and svc.port then
        log(string.format("found %s at %s:%d", svc.name, ip, svc.port))
        found = { ip = ip, port = svc.port, name = svc.name }
        if by_ip then C.DeviceName.String = svc.name end
        self.discovered()
        return
      end
      if match and not svc.port then
        -- Ask for the SRV record of this instance.
        udp:Send(C.IPAddress.String ~= "" and C.IPAddress.String or "224.0.0.251", mdns_port,
          mdns.query(self.mdns_id, { svc.full_name }, mdns.T.SRV))
      end
    end
  end

  local function discover(next_step)
    self.state = "discovering"
    self.discovered = next_step
    found = nil
    status(S.INITIALIZING, "Discovering…")
    if not udp then
      udp = env.UdpSocket.New()
      udp.Data = on_mdns
      udp:Open()
    end
    self.mdns_id = (string.unpack("<I2", random.bytes(2)))
    local target = C.IPAddress.String ~= "" and C.IPAddress.String or "224.0.0.251"
    local tries = 0
    local function ask()
      if self.state ~= "discovering" then return end
      tries = tries + 1
      if tries > DISCOVERY_TRIES then
        status(S.NOT_PRESENT, "Apple TV not found")
        self.state = "idle"
        after(NOT_FOUND_RETRY, function() discover(next_step) end)
        return
      end
      log("mDNS query to " .. target)
      udp:Send(target, mdns_port, mdns.query(self.mdns_id, { mdns.SERVICE }))
      after(DISCOVERY_INTERVAL, ask)
    end
    ask()
  end

  ------------------------------------------------------------ frames

  local handle_frame -- forward

  local function on_socket(s, event, err)
    if s ~= sock then return end
    local E = env.TcpSocket.Events
    if event == E.Connected then
      log("TCP connected")
      self.on_connected()
    elseif event == E.Data then
      reader:push(s:Read(s.BufferLength))
      while sock == s do
        local ty, header, payload = reader:next()
        if not ty then break end
        handle_frame(ty, header, payload)
      end
    elseif event == E.Closed or event == E.Error or event == E.Timeout then
      log("TCP " .. tostring(event) .. (err and (": " .. tostring(err)) or ""))
      if self.state == "pairing" then
        fail("Pairing interrupted", false)
        status(S.FAULT, "Pairing interrupted; press Pair to try again")
      else
        fail("Connection lost", true)
      end
    end
  end

  local function connect(on_connected)
    close_socket()
    reader = frame.reader()
    self.on_connected = on_connected
    sock = env.TcpSocket.New()
    sock.ReconnectTimeout = 0 -- reconnecting needs a fresh pair-verify; we do it
    sock.EventHandler = on_socket
    log(string.format("connecting to %s:%d", found.ip, found.port))
    sock:Connect(found.ip, found.port)
  end

  local function decode_auth(payload)
    local msg = opack.decode(payload)
    if type(msg) ~= "table" then return nil end
    return msg
  end

  ------------------------------------------------------------ session

  ------------------------------------------------------------ apps

  local prop = env.Properties and env.Properties["App Buttons"]
  local app_count = tonumber(prop and prop.Value) or 0
  local slots = apps_mod.new(app_count)

  local function apps_path() return "media/AppleTV-IP/" .. storage_key() .. "-apps.txt" end

  local function show_slots()
    local choices = slots:choices()
    for i = 1, app_count do
      local slot = slots:slot(i)
      local sel = C[app_key(i, "Select")]
      sel.Choices = choices
      sel.String = slot.id == "-" and "-" or (slot.label or "")
      C[app_key(i, "Launch")].Legend = slot.name
      C[app_key(i, "Name")].String = slot.name
    end
  end

  local function fetch_apps()
    if app_count == 0 then return end
    if self.state ~= "ready" or not session then return log("app list: not connected") end
    session:request("FetchLaunchableApplicationsEvent", opack.dict(), function(msg, err)
      if not msg then return log("app list failed: " .. tostring(err)) end
      local list = {}
      if type(msg._c) == "table" then
        for id, name in opack.pairs(msg._c) do
          if type(id) == "string" and type(name) == "string" then list[#list + 1] = { id, name } end
        end
      end
      log(string.format("app list: %d apps", #list))
      slots:set_list(list)
      if slots:prefill() then write_file(apps_path(), slots:save()) end
      show_slots()
    end)
  end

  ------------------------------------------------------------ playback

  local flags = 0

  local function set_led(name, on)
    C[name].Boolean = on
    C[name].Value = on and 1 or 0
  end

  local function show_flags(f)
    flags = f
    for name, bit in pairs(M.FLAGS) do set_led(name, f & bit ~= 0) end
  end

  local function mcc(code, args, label)
    if self.state ~= "ready" or not session then return log(label .. " ignored: not connected") end
    local c = opack.dict()
    c._mcc = code
    for _, kv in ipairs(args or {}) do c[kv[1]] = kv[2] end
    session:request("_mcc", c, function(_, err)
      if err then log(label .. " failed: " .. err) end
    end)
  end

  ------------------------------------------------------------ keyboard

  local kb_queue, kb_busy = {}, false

  local function show_keyboard(active, text)
    set_led("KeyboardActive", active)
    if text then C.KeyboardText.String = text end
  end

  local function kb_next()
    if kb_busy or #kb_queue == 0 then return end
    if self.state ~= "ready" or not session then kb_queue = {}; return end
    local job = table.remove(kb_queue, 1)
    -- Letters typed faster than the Apple TV answers go out together.
    while job[1] == "append" and kb_queue[1] and kb_queue[1][1] == "append" do
      job[2] = job[2] .. table.remove(kb_queue, 1)[2]
    end
    kb_busy = true
    local g = self.generation
    keyboard.run(session, job[1], job[2], function(text, err)
      if g ~= self.generation then return end
      kb_busy = false
      if not text then
        log("keyboard: " .. tostring(err))
        if err == "no text field" then
          show_keyboard(false)
          kb_queue = {}
        end
      else
        show_keyboard(true, text)
      end
      kb_next()
    end)
  end

  local function kb(op, arg)
    if self.state ~= "ready" or not session then return log("keyboard ignored: not connected") end
    kb_queue[#kb_queue + 1] = { op, arg }
    kb_next()
  end

  -- Event handlers for a new session.
  function self.on_session(s)
    kb_queue, kb_busy = {}, false
    s:on_event("_iMC", function(content)
      if type(content) == "table" and math.type(content._mcF) == "integer" then
        show_flags(content._mcF)
      end
    end)
    s:on_event("_tiStarted", function(content)
      local tiD = keyboard.tiD_of(content)
      local text
      if tiD then text = select(2, keyboard.read_state(tiD)) end
      show_keyboard(true, text or "")
    end)
    s:on_event("_tiStopped", function() show_keyboard(false) end)
  end

  local function session_ready()
    self.state = "ready"
    self.attempt = 0
    status(S.OK, "Connected")
    C.Connected.Boolean = true
    C.Connected.Value = 1
    fetch_apps()
    np:start()
  end

  -- Run the startup requests one after another, as pyatv does.
  local function start_session(creds)
    self.state = "starting"
    local out_key, in_key = verify:keys()
    session = session_mod.new(out_key, in_key, write)
    local g = self.generation
    -- Handle each decoded message in a callback of its own (see session.defer).
    session.defer = function(fn)
      env.Timer.CallAfter(function() if g == self.generation then fn() end end, 0)
    end
    self.on_session(session)

    local function dict(t)
      local d = opack.dict()
      for _, kv in ipairs(t) do d[kv[1]] = kv[2] end
      return d
    end

    local id_hex = (creds.client_id:gsub("[^%x]", "")):sub(1, 12):lower()
    local steps = {
      { "_systemInfo", dict({
          { "_bf", 0 }, { "_cf", 512 }, { "_clFl", 128 },
          { "_i", id_hex },
          { "_idsID", opack.bytes(creds.client_id) },
          { "_pubID", "02:51:53:59:53:00" },
          { "_sf", 256 }, { "_sv", "170.18" },
          { "model", "iPhone10,6" }, { "name", pairing.DISPLAY_NAME },
        }) },
      { "_touchStart", dict({ { "_height", 1000.0 }, { "_tFl", 0 }, { "_width", 1000.0 } }) },
      { "_sessionStart", dict({
          { "_srvT", "com.apple.tvremoteservices" },
          { "_sid", (string.unpack("<I4", random.bytes(4))) },
        }) },
      { "TVRCSessionStart", dict({ { "ProtocolVersionKey", "1.2" } }), optional = true },
      { "_tiStart", dict({}), optional = true },
    }

    local i = 0
    local function next_request()
      if g ~= self.generation then return end
      i = i + 1
      local step = steps[i]
      if not step then
        local interest = opack.dict()
        interest._regEvents = opack.array({ "_iMC" })
        session:event("_interest", interest)
        return session_ready()
      end
      local answered = false
      session:request(step[1], step[2], function(_, err)
        answered = true
        if g ~= self.generation then return end
        if err and not step.optional then
          return fail(step[1] .. " failed: " .. err, true)
        end
        if err then log(step[1] .. " not supported: " .. err) end
        next_request()
      end)
      after(REQUEST_TIMEOUT, function()
        if not answered then fail(step[1] .. " timed out", true) end
      end)
    end
    next_request()
  end

  ------------------------------------------------------------ pair-verify

  local function start_verify(creds)
    self.state = "verifying"
    status(S.INITIALIZING, "Connecting…")
    verify = pairing.verify(creds)
    worker:submit(verify:m1_task(), write, function(e) fail("pair-verify failed: " .. tostring(e), true) end)
    self.creds = creds
  end

  local function verify_frame(ty, payload)
    if ty ~= frame.T.pv_next then return log("ignoring frame type " .. ty .. " during verify") end
    local msg = decode_auth(payload)
    if not msg then return fail("bad pair-verify message", true) end
    local items = msg._pd and tlv8.decode(msg._pd.data)
    local state = items and items[6] and items[6]:byte(1)
    if state == 2 then
      worker:submit(verify:m2_task(msg), function(bytes)
        if not bytes then
          local err = verify.err or ""
          if err:find("^Pair required") or err == "Apple TV signature invalid" then
            -- These credentials do not match this Apple TV: retrying cannot help.
            fail(err, false)
            status(S.COMPROMISED, "Pair required")
          else
            fail(verify.err or "pair-verify failed", true)
          end
          return
        end
        write(bytes)
      end, function(e) fail("pair-verify failed: " .. tostring(e), true) end)
    elseif state == 4 then
      local ok, err = verify:on_m4(msg)
      if not ok then
        fail(err, false)
        status(S.COMPROMISED, err)
        return
      end
      log("pair-verify done")
      start_session(self.creds)
    else
      fail("unexpected pair-verify state " .. tostring(state), true)
    end
  end

  ------------------------------------------------------------ pair-setup

  local function pair_fail(text)
    fail("pairing: " .. text, false)
    status(S.FAULT, text)
    self.pairing = false
  end

  local function pair_frame(ty, payload)
    if ty ~= frame.T.ps_next then return log("ignoring frame type " .. ty .. " during pairing") end
    local msg = decode_auth(payload)
    if not msg then return pair_fail("Pairing failed: bad message") end
    local items = msg._pd and tlv8.decode(msg._pd.data)
    local state = items and items[6] and items[6]:byte(1)
    if state == 2 then
      local ok, err = setup:on_m2(msg)
      if not ok then return pair_fail(err) end
      self.pair_step = "pin"
      status(S.INITIALIZING, np.enabled and "Pairing… enter PIN 1 of 2 shown on the TV"
        or "Pairing… enter the PIN shown on the TV")
      if C.PIN.String:match("^%d%d%d%d$") and self.pin_ready then self.submit_pin() end
    elseif state == 4 then
      local ok, err = setup:on_m4(msg)
      if not ok then return pair_fail(err) end
      worker:submit(setup:m5_task(), write, function(e) pair_fail("Pairing failed: " .. tostring(e)) end)
    elseif state == 6 then
      worker:submit(setup:m6_task(msg), function(creds)
        if not creds then return pair_fail(setup.err or "Pairing failed") end
        save(creds)
        log("paired")
        reset()
        if np.enabled then return self.pair_airplay() end
        self.pairing = false
        self.state = "idle"
        self.connect_now()
      end, function(e) pair_fail("Pairing failed: " .. tostring(e)) end)
    else
      pair_fail("Pairing failed: unexpected state " .. tostring(state))
    end
  end

  handle_frame = function(ty, header, payload)
    if self.state == "pairing" then
      pair_frame(ty, payload)
    elseif self.state == "verifying" then
      verify_frame(ty, payload)
    elseif session then
      worker:submit(session:receive_task(ty, header, payload), function(ok)
        if not ok then fail("session error: " .. tostring(session and session.err), true) end
      end, function(e) fail("session error: " .. tostring(e), true) end)
    end
  end

  -- Step 2 of 2 with Now Playing on: pair AirPlay on the same Apple TV.
  function self.pair_airplay()
    self.state = "pairing_airplay"
    C.PIN.String = ""
    status(S.INITIALIZING, "Pairing… starting step 2 of 2")
    np:pair(function()
      status(S.INITIALIZING, "Pairing… enter PIN 2 of 2 shown on the TV")
    end, function(ok, err)
      self.pairing = false
      self.state = "idle"
      if not ok then log("Now Playing pairing failed: " .. tostring(err)) end
      self.connect_now()
    end)
  end

  function self.submit_pin()
    if self.state ~= "pairing" or self.pair_step ~= "pin" then return end
    local pin = C.PIN.String:match("^%s*(%d%d%d%d)%s*$")
    if not pin then return end
    self.pair_step = "working"
    C.PIN.String = ""
    status(S.INITIALIZING, "Pairing… working (about 15 s)")
    worker:submit(setup:m3_task(pin), function(bytes)
      if not bytes then return pair_fail(setup.err or "Pairing failed") end
      write(bytes)
    end, function(e) pair_fail("Pairing failed: " .. tostring(e)) end)
  end

  local function start_pairing()
    reset()
    self.pairing = true
    self.pin_ready = false
    C.PIN.String = ""
    discover(function()
      self.state = "pairing"
      self.pair_step = "m1"
      status(S.INITIALIZING, "Pairing… starting")
      connect(function()
        setup = pairing.setup()
        write(setup:m1())
      end)
    end)
  end

  ------------------------------------------------------------ connect

  function self.connect_now()
    reset()
    local creds, why = current_credentials()
    if not creds then
      self.state = "idle"
      status(S.COMPROMISED, why)
      return
    end
    discover(function()
      self.state = "connecting"
      status(S.INITIALIZING, "Connecting…")
      connect(function() start_verify(creds) end)
    end)
  end

  schedule_retry = function(reason)
    self.attempt = self.attempt + 1
    local delay = BACKOFF[math.min(self.attempt, #BACKOFF)]
    status(S.FAULT, string.format("Connection lost, retrying in %ds", delay))
    log(reason)
    after(delay, function() self.connect_now() end)
  end

  ------------------------------------------------------------ controls

  for name, code in pairs(M.HID) do
    C[name].EventHandler = function(ctl)
      if self.state ~= "ready" or not session then
        return log(name .. " ignored: not connected")
      end
      session:hid(code, ctl.Boolean)
    end
  end

  for name, code in pairs(M.MCC) do
    C[name].EventHandler = function()
      if self.state ~= "ready" or not session then
        return log(name .. " ignored: not connected")
      end
      local c = opack.dict()
      c._mcc = code
      session:request("_mcc", c, function(_, err)
        if err then log(name .. " failed: " .. err) end
      end)
    end
  end

  slots:load(read_file(apps_path()))
  show_slots()
  for i = 1, app_count do
    C[app_key(i, "Select")].EventHandler = function(ctl)
      if slots:select(i, ctl.String) then write_file(apps_path(), slots:save()) end
      show_slots() -- also puts back a choice that is not an installed app
    end
    C[app_key(i, "Launch")].EventHandler = function()
      local slot = slots:slot(i)
      if self.state ~= "ready" or not session then
        return log(string.format("app %d ignored: not connected", i))
      end
      if not slot.installed then
        return log(string.format("app %d: no installed app in this slot (%s)", i, tostring(slot.id)))
      end
      local c = opack.dict()
      c._bundleID = slot.id
      log("opening " .. slot.name)
      session:request("_launchApp", c, function(_, err)
        if err then log("opening " .. slot.name .. " failed: " .. err) end
      end)
    end
  end
  if app_count > 0 then C.RefreshApps.EventHandler = function() fetch_apps() end end

  function self.clear_feedback()
    show_flags(0)
    show_keyboard(false)
    kb_queue, kb_busy = {}, false
  end

  C.SkipBack.EventHandler = function() mcc(7, { { "_skpS", -SKIP_SECONDS } }, "SkipBack") end
  C.SkipForward.EventHandler = function() mcc(7, { { "_skpS", SKIP_SECONDS } }, "SkipForward") end
  for name, codes in pairs(M.MCC_HOLD) do
    C[name].EventHandler = function(ctl) mcc(ctl.Boolean and codes[1] or codes[2], nil, name) end
  end

  for name, ch in pairs(M.KEYS) do
    C[name].EventHandler = function()
      local c = ch
      if C.KeyShift.Boolean and c:match("%l") then c = c:upper() end
      kb("append", c)
    end
  end
  C.KeyBackspace.EventHandler = function() kb("backspace") end
  C.KeyClear.EventHandler = function() kb("clear") end
  C.KeyboardEntry.EventHandler = function(ctl) kb("set", ctl.String) end

  C.Pair.EventHandler = function() start_pairing() end
  C.PIN.EventHandler = function()
    if self.state == "pairing_airplay" then
      local pin = C.PIN.String:match("^%s*(%d%d%d%d)%s*$")
      if pin and np:pin(pin) then
        C.PIN.String = ""
        status(S.INITIALIZING, "Pairing… working, step 2 of 2 (about 15 s)")
      end
      return
    end
    self.pin_ready = true
    self.submit_pin()
  end
  C.Unpair.EventHandler = function()
    reset()
    save(nil)
    np:unpair()
    self.state = "idle"
    status(S.COMPROMISED, "Not paired")
  end
  C.Credentials.EventHandler = function()
    if C.Credentials.String == "" then return end
    if not credentials.parse(C.Credentials.String) then
      return status(S.COMPROMISED, "Credentials invalid")
    end
    save(credentials.parse(C.Credentials.String))
    self.attempt = 0
    self.connect_now()
  end
  local function settings_changed()
    self.attempt = 0
    self.connect_now()
  end
  C.DeviceName.EventHandler = settings_changed
  C.IPAddress.EventHandler = settings_changed

  -- Start a moment after load so the design is fully running.
  status(S.INITIALIZING, "Starting…")
  -- (Not if Pair was pressed in the meantime: that would cut the pairing off.)
  env.Timer.CallAfter(function()
    if not self.pairing then self.connect_now() end
  end, 0.5)

  M._state = self -- for tests
  return self
end

return M
