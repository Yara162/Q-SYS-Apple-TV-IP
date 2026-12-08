-- The Now Playing side of the plugin (with the "Now Playing" property on): the
-- AirPlay 2 session (airplay/connection.lua) beside the Companion one, its
-- pairing (the second PIN), and the Now Playing controls.
--
--   local np = nowplaying.new(h)
--   h: env, Controls, log(text), storage_key(), read_file(path),
--      write_file(path, text), remove_file(path), target() -> {ip} or nil
--      (the Apple TV found by discovery)
--   np.enabled
--   np:start()          the Companion session is ready: connect AirPlay
--   np:stop()           Companion went down (or reconnects), or pairing
--                       restarts: close AirPlay
--   np:pair(on_pin, on_done)  second pairing step; on_pin() when the TV
--                       shows PIN 2 of 2, on_done(ok, err)
--   np:pin(pin) -> true if the PIN was for AirPlay pairing
--   np:pairing() -> true while AirPlay pairing is in progress
--   np:unpair()         forget the AirPlay credentials

local worker_mod = require("runtime.worker")
local credentials = require("companion.credentials")
local connection = require("airplay.connection")
local mrp = require("airplay.mrp")
local pairing = require("companion.pairing")

local M = {}

M.BACKOFF = { 2, 4, 8, 30 }
local STATE_TEXT = { "Playing", "Paused", "Stopped", "Loading", "Seeking" }
local REPEAT_TEXT = { "Off", "One", "All" }
local SHUFFLE_TEXT = { "Off", "Albums", "Songs" }
-- The order the iPhone's Now Playing screen steps through.
local NEXT_REPEAT = { [mrp.REPEAT.off] = mrp.REPEAT.all, [mrp.REPEAT.all] = mrp.REPEAT.one,
  [mrp.REPEAT.one] = mrp.REPEAT.off }

M.TEXT_OUTPUTS = { "NPApp", "NPTitle", "NPArtist", "NPAlbum", "NPGenre", "NPState", "NPPosition",
  "NPDuration", "NPRepeat", "NPShuffle" }
M.BUTTONS = { "NPPlayPause", "NPPrevious", "NPNext", "NPRepeatButton", "NPShuffleButton" }

function M.enabled(props)
  local p = props and props["Now Playing"]
  local v = p and p.Value
  return v == true or v == "true" or v == "On" or v == 1
end

-- Seconds as m:ss, or h:mm:ss from an hour.
function M.clock(seconds)
  if not seconds or seconds ~= seconds or seconds < 0 then return "" end
  local s = math.floor(seconds + 0.5)
  if s >= 3600 then
    return string.format("%d:%02d:%02d", s // 3600, s % 3600 // 60, s % 60)
  end
  return string.format("%d:%02d", s // 60, s % 60)
end

-- The local address for the RTSP URI: Q-SYS's Network.Interfaces(), if any.
local function local_ip(env)
  local net = env.Network
  if not net or not net.Interfaces then return nil end
  local ok, list = pcall(net.Interfaces)
  if not ok or type(list) ~= "table" then return nil end
  for _, i in ipairs(list) do
    if type(i) == "table" and type(i.Address) == "string" and i.Address ~= "" and i.Address ~= "0.0.0.0" then
      return i.Address
    end
  end
end

function M.new(h)
  local env, C = h.env, h.Controls
  local np = { enabled = M.enabled(env.Properties), generation = 0, attempt = 0 }
  if not np.enabled then
    function np.start() end
    function np.stop() end
    function np.pin() return false end
    function np.pairing() return false end
    function np.unpair() end
    function np.pair(_, _, on_done) on_done(true) end
    return np
  end

  local worker = worker_mod.new(function(fn) env.Timer.CallAfter(fn, 0) end)
  local conn, current, pairing_now
  local function log(text) h.log(text) end

  local function path() return "media/AppleTV-IP/" .. h.storage_key() .. "-airplay.txt" end

  local function led(on)
    C.NowPlayingConnected.Boolean = on
    C.NowPlayingConnected.Value = on and 1 or 0
  end

  local function np_status(text) C.NPStatus.String = text end

  local function clear()
    current = nil
    for _, name in ipairs(M.TEXT_OUTPUTS) do C[name].String = "" end
    C.NPProgress.Value = 0
  end

  local function save(creds)
    local s = creds and credentials.format(creds) or ""
    C.AirPlayCredentials.String = s
    if s == "" then h.remove_file(path()) else h.write_file(path(), s) end
  end

  local function load()
    local s = C.AirPlayCredentials.String
    if s == "" then
      s = h.read_file(path()) or ""
      if s ~= "" then C.AirPlayCredentials.String = s end
    end
    if s == "" then return nil, "Pair to enable Now Playing" end
    local creds = credentials.parse(s)
    if not creds then return nil, "AirPlay credentials invalid" end
    return creds
  end

  ------------------------------------------------------------ display

  local function show_position()
    if not current then return end
    local pos = mrp.position(current, (env.os or os).time())
    local dur = current.duration
    if pos and dur and dur > 0 and pos > dur then pos = dur end
    C.NPPosition.String = M.clock(pos)
    C.NPProgress.Value = (pos and dur and dur > 0) and math.floor(pos / dur * 1000 + 0.5) or 0
  end

  local function show(n)
    current = n
    C.NPApp.String = n.app or n.bundle or ""
    C.NPTitle.String = n.title or ""
    C.NPArtist.String = n.artist or n.series or ""
    C.NPAlbum.String = n.album or ""
    C.NPGenre.String = n.genre or ""
    C.NPState.String = n.state and STATE_TEXT[n.state] or (n.app and "Idle" or "")
    C.NPDuration.String = M.clock(n.duration)
    C.NPRepeat.String = n.repeat_mode and REPEAT_TEXT[n.repeat_mode] or ""
    C.NPShuffle.String = n.shuffle_mode and SHUFFLE_TEXT[n.shuffle_mode] or ""
    show_position()
  end

  local function tick()
    local g = np.generation
    env.Timer.CallAfter(function()
      if g ~= np.generation then return end
      show_position()
      tick()
    end, 1)
  end

  ------------------------------------------------------------ session

  local function base_env()
    local target = h.target()
    return {
      ip = target and target.ip, port = env.airplay_port or connection.PORT, local_ip = local_ip(env),
      name = pairing.DISPLAY_NAME,
      tcp = function() return env.TcpSocket.New() end, events = env.TcpSocket.Events,
      after = function(delay, fn) env.Timer.CallAfter(fn, delay) end,
      defer = function(fn) env.Timer.CallAfter(fn, 0) end,
      worker = worker, log = log,
    }
  end

  local connect -- forward

  local function retry_later(reason)
    np.attempt = np.attempt + 1
    local delay = M.BACKOFF[math.min(np.attempt, #M.BACKOFF)]
    np_status(string.format("Lost, retrying in %ds", delay))
    log("Now Playing: " .. reason)
    local g = np.generation
    env.Timer.CallAfter(function() if g == np.generation then connect() end end, delay)
  end

  connect = function()
    if conn then conn:close() end
    worker:clear()
    local creds, why = load()
    if not creds then
      np_status(why)
      return
    end
    local e = base_env()
    if not e.ip then return np_status("Waiting for the Apple TV") end
    np_status("Connecting…")
    e.on_ready = function()
      np.attempt = 0
      led(true)
      np_status("Connected")
    end
    e.on_now_playing = show
    e.on_closed = function(reason, retry)
      led(false)
      clear()
      if retry then
        retry_later(reason)
      else
        np_status(reason:find("^Pair required") and "Pair required" or reason)
      end
    end
    conn = connection.new(e)
    conn:connect(creds)
  end

  function np.start()
    np.generation = np.generation + 1
    np.attempt = 0
    tick()
    connect()
  end

  function np.stop()
    np.generation = np.generation + 1
    pairing_now = false
    if conn then conn:close() end
    worker:clear()
    led(false)
    clear()
    np_status(load() and "Waiting for the remote connection" or "Pair to enable Now Playing")
  end

  ------------------------------------------------------------ pairing

  function np.pair(_, on_pin, on_done)
    np.stop()
    pairing_now = true
    local e = base_env()
    e.on_pin = on_pin
    e.on_paired = function(creds)
      pairing_now = false
      save(creds)
      log("Now Playing: paired")
      on_done(true)
    end
    e.on_closed = function(reason)
      pairing_now = false
      np_status("Pairing failed: " .. reason)
      on_done(false, reason)
    end
    conn = connection.new(e)
    conn:pair()
  end

  function np.pin(_, pin)
    if not (pairing_now and conn and conn.state == "pin") then return false end
    return conn:pin(pin)
  end

  function np.pairing() return pairing_now == true end

  function np.unpair()
    np.stop()
    save(nil)
    np_status("Pair to enable Now Playing")
  end

  ------------------------------------------------------------ controls

  local function send(label, protobuf)
    if not (conn and conn.state == "ready") then return log(label .. " ignored: Now Playing not connected") end
    conn:send(protobuf)
  end

  C.NPPlayPause.EventHandler = function() send("play/pause", mrp.command(mrp.CMD.toggle)) end
  C.NPNext.EventHandler = function() send("next", mrp.command(mrp.CMD.next)) end
  C.NPPrevious.EventHandler = function() send("previous", mrp.command(mrp.CMD.previous)) end
  C.NPRepeatButton.EventHandler = function()
    local mode = current and current.repeat_mode or mrp.REPEAT.off
    send("repeat", mrp.set_repeat(NEXT_REPEAT[mode] or mrp.REPEAT.off))
  end
  C.NPShuffleButton.EventHandler = function()
    local mode = current and current.shuffle_mode or mrp.SHUFFLE.off
    send("shuffle", mrp.set_shuffle(mode == mrp.SHUFFLE.off and mrp.SHUFFLE.songs or mrp.SHUFFLE.off))
  end
  C.NPProgress.EventHandler = function(ctl)
    if not current or not current.duration or current.duration <= 0 then
      return log("seek ignored: nothing with a duration is playing")
    end
    if not current.can.seek then
      show_position()
      return log("seek ignored: " .. (current.app or "this app") .. " does not allow seeking")
    end
    local seconds = ctl.Value / 1000 * current.duration
    log(string.format("seek to %.1f s", seconds))
    send("seek", mrp.seek(seconds))
  end
  C.AirPlayCredentials.EventHandler = function(ctl)
    if ctl.String == "" then return end
    local creds = credentials.parse(ctl.String)
    if not creds then return np_status("AirPlay credentials invalid") end
    save(creds)
    if h.ready() then np.start() end
  end

  led(false)
  clear()
  np_status(load() and "Waiting for the remote connection" or "Pair to enable Now Playing")
  return np
end

return M
