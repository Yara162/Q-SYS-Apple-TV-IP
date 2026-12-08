-- One AirPlay 2 remote-control session to an Apple TV, for Now Playing,
-- following pyatv 0.18.0 (protocols/airplay/ap2_session.py, auth/hap.py,
-- channels.py, support/rtsp.py, protocols/mrp/protocol.py):
--
--   pairing: POST /pair-pin-start, /pair-setup x3 (raw TLV8 bodies)
--   connect: POST /pair-verify x2, then HAP framing on the control link
--            (Control-Salt); RTSP SETUP -> event link (Events-Salt), RECORD,
--            SETUP streams -> data link (DataStream-Salt<seed>); on the data
--            link DEVICE_INFO (wait for the Apple TV's), SET_CONNECTION_STATE,
--            CLIENT_UPDATES_CONFIG; then POST /feedback every 2 s.
--
--   local c = connection.new(env)
--   env: ip, port (7000), local_ip, name, tcp() -> new TcpSocket, events
--        (TcpSocket.Events), after(delay, fn), defer(fn) (a fresh timer
--        callback), worker (runtime/worker.lua), log(text), and callbacks:
--        on_pin()              pair-setup wants the PIN shown on the TV
--        on_paired(creds)      pairing done (credentials table)
--        on_ready()            Now Playing session is up
--        on_now_playing(np)    the model changed (airplay/mrp.lua)
--        on_closed(reason, retry)  failed or lost; retry false when only
--                              pairing again can help
--   c:pair()  c:pin(pin)  c:connect(creds)  c:close()
--   c:send(protobuf) -> true if sent (ready only)
--   c.state: idle, pairing, pin, paired, verifying, setup, ready, closed
--   c.model: the mrp.state() of this session

local task = require("task")
local random = require("runtime.random")
local pairing = require("companion.pairing")
local tlv8 = require("codec.tlv8")
local bplist = require("codec.bplist")
local hap_mod = require("airplay.hap")
local http = require("airplay.http")
local ds = require("airplay.datastream")
local mrp = require("airplay.mrp")

local M = {}

M.PORT = 7000
M.TIMEOUT = 10
M.FEEDBACK_INTERVAL = 2

local PAIR_HEADERS = {
  { "User-Agent", "AirPlay/320.20" }, { "Connection", "keep-alive" },
  { "X-Apple-HKP", 3 }, { "Content-Type", "application/octet-stream" },
}

local Conn = {}
Conn.__index = Conn

function M.new(env)
  return setmetatable({ env = env, state = "idle", generation = 0, links = {} }, Conn)
end

local function log(self, text) if self.env.log then self.env.log("AirPlay: " .. text) end end

-- Run fn later only if this session is still the current one.
function Conn:later(delay, fn)
  local g = self.generation
  local wrapped = function() if g == self.generation then fn() end end
  if delay == 0 then self.env.defer(wrapped) else self.env.after(delay, wrapped) end
end

function Conn:submit(t, on_done)
  local g = self.generation
  self.env.worker:submit(t, function(result)
    if g == self.generation then on_done(result) end
  end, function(err)
    if g == self.generation then self:fail("internal error: " .. tostring(err), true) end
  end)
end

function Conn:close()
  self.generation = self.generation + 1
  for _, l in pairs(self.links) do
    local s = l.sock
    pcall(function() s.EventHandler = function() end end)
    pcall(function() s:Disconnect() end)
  end
  self.links = {}
  self.pending = nil
  self.queue = {}
  if self.state ~= "idle" then self.state = "closed" end
end

function Conn:fail(reason, retry)
  if self.state == "closed" or self.state == "idle" then return end
  log(self, "failed: " .. reason)
  self:close()
  if self.env.on_closed then self.env.on_closed(reason, retry) end
end

---------------------------------------------------------------- links

-- A TCP link; incoming bytes go through HAP once l.hap is set, then to
-- l.consume(plain).
function Conn:open(name, port, on_connected, consume)
  local env, g = self.env, self.generation
  local l = { name = name, consume = consume }
  l.sock = env.tcp()
  pcall(function() l.sock.ReconnectTimeout = 0 end)
  l.sock.EventHandler = function(s, event, err)
    if g ~= self.generation then return end
    local E = env.events
    if event == E.Connected then
      log(self, name .. " link connected")
      on_connected()
    elseif event == E.Data then
      local bytes = s:Read(s.BufferLength)
      if l.hap then
        self:submit(l.hap:receive_task(bytes), function(plain)
          if plain == false then return self:fail(name .. " link failed authentication", true) end
          if #plain > 0 then l.consume(plain) end
        end)
      else
        l.consume(bytes)
      end
    else
      self:fail(name .. " link " .. tostring(event) .. (err and (": " .. tostring(err)) or ""), true)
    end
  end
  self.links[name] = l
  log(self, string.format("connecting %s link to %s:%d", name, env.ip, port))
  l.sock:Connect(env.ip, port)
  return l
end

-- Send on a link: sealed as a task when encrypted, so sends stay in order
-- with each other and never share a callback with other heavy work.
function Conn:write(l, bytes)
  local function put(b)
    local ok, err = pcall(function() l.sock:Write(b) end)
    if not ok then self:fail(l.name .. " write failed: " .. tostring(err), true) end
  end
  if l.hap then self:submit(l.hap:seal_task(bytes), put) else put(bytes) end
end

---------------------------------------------------------------- control

-- Requests on the control link, one at a time, answered in order.
function Conn:request(method, uri, protocol, headers, body, on_reply)
  self.queue[#self.queue + 1] = { method, uri, protocol, headers, body, on_reply }
  if not self.pending then self:next_request() end
end

function Conn:next_request()
  local r = table.remove(self.queue, 1)
  if not r then return end
  self.pending = r
  local control = self.links.control
  self:write(control, http.request(r[1], r[2], r[3], r[4], r[5]))
  local id = {}
  self.pending_id = id
  self:later(M.TIMEOUT, function()
    if self.pending_id == id then self:fail("no reply to " .. r[1] .. " " .. r[2], true) end
  end)
end

function Conn:on_control(plain)
  local p = self.control_parser
  p:push(plain)
  while true do
    local msg, err = p:next()
    if err then return self:fail(err, true) end
    if not msg then return end
    local r = self.pending
    if not r then
      log(self, "unexpected message on control link: " .. msg.start)
    else
      self.pending, self.pending_id = nil, nil
      -- Each reply is handled in a callback of its own.
      self:later(0, function()
        r[6](msg)
        if not self.pending then self:next_request() end
      end)
    end
  end
end

function Conn:open_control(on_connected)
  self.queue, self.pending = {}, nil
  self.control_parser = http.parser()
  self:open("control", self.env.port or M.PORT, on_connected, function(plain) self:on_control(plain) end)
end

local function post_tlv(self, path, body, on_body)
  self:request("POST", path, "HTTP/1.1", PAIR_HEADERS, body, function(msg)
    if msg.code ~= 200 then
      -- A refused pair-verify means pairing again; anything else may pass.
      return self:fail(path .. " answered " .. tostring(msg.code), path ~= "/pair-verify")
    end
    on_body(msg.body)
  end)
end

---------------------------------------------------------------- pairing

function Conn:pair()
  self:close()
  self.generation = self.generation + 1
  self.state = "pairing"
  self.setup = pairing.setup({ airplay = true })
  self:open_control(function()
    post_tlv(self, "/pair-pin-start", nil, function()
      post_tlv(self, "/pair-setup", self.setup:m1(), function(body)
        local ok, err = self.setup:on_m2(body)
        if not ok then return self:fail(err, false) end
        self.state = "pin"
        if self.env.on_pin then self.env.on_pin() end
      end)
    end)
  end)
end

function Conn:pin(pin)
  if self.state ~= "pin" then return false end
  self.state = "pairing"
  local s = self.setup
  self:submit(s:m3_task(pin), function(m3)
    if not m3 then return self:fail(s.err or "pairing failed", false) end
    post_tlv(self, "/pair-setup", m3, function(m4)
      local ok, err = s:on_m4(m4)
      if not ok then return self:fail(err, false) end
      self:submit(s:m5_task(), function(m5)
        post_tlv(self, "/pair-setup", m5, function(m6)
          self:submit(s:m6_task(m6), function(creds)
            if not creds then return self:fail(s.err or "pairing failed", false) end
            log(self, "paired")
            self:close()
            self.state = "paired"
            if self.env.on_paired then self.env.on_paired(creds) end
          end)
        end)
      end)
    end)
  end)
  return true
end

---------------------------------------------------------------- session

local function hex_id(n)
  local b = random.bytes(n)
  return (b:gsub(".", function(c) return string.format("%02X", c:byte()) end))
end

-- A MAC-style device id derived from the pairing id, stable per pairing.
local function device_id(client_id)
  local h = (client_id:gsub("[^%x]", "")):upper()
  h = (h .. "000000000000"):sub(1, 10)
  return "02:" .. h:sub(1, 2) .. ":" .. h:sub(3, 4) .. ":" .. h:sub(5, 6) .. ":" .. h:sub(7, 8) .. ":" .. h:sub(9, 10)
end

function Conn:rtsp(method, uri, body, on_reply)
  local headers = {
    { "CSeq", self.cseq }, { "DACP-ID", self.dacp_id }, { "Active-Remote", self.active_remote },
    { "Client-Instance", self.dacp_id },
  }
  self.cseq = self.cseq + 1
  local bytes
  if body then
    headers[#headers + 1] = { "Content-Type", "application/x-apple-binary-plist" }
    bytes = bplist.encode(body)
  end
  self:request(method, uri or self.uri, "RTSP/1.0", headers, bytes, function(msg)
    if msg.code ~= 200 then return self:fail(method .. " answered " .. tostring(msg.code), true) end
    local plist
    if #msg.body > 0 then
      plist = bplist.decode(msg.body)
      if plist == nil then return self:fail(method .. " reply is not a plist", true) end
    end
    on_reply(plist or {})
  end)
end

function Conn:connect(creds)
  self:close()
  self.generation = self.generation + 1
  self.state = "verifying"
  self.creds = creds
  self.model = mrp.state()
  local v = pairing.verify(creds, { airplay = true })
  self.verifier = v
  self:open_control(function()
    self:submit(v:m1_task(), function(m1)
      post_tlv(self, "/pair-verify", m1, function(m2)
        self:submit(v:m2_task(m2), function(m3)
          if not m3 then
            local err = v.err or "pair-verify failed"
            return self:fail(err, not (err:find("^Pair required") or err == "Apple TV signature invalid"))
          end
          post_tlv(self, "/pair-verify", m3, function(m4)
            local ok, err = v:on_m4(m4)
            if not ok then return self:fail(err, false) end
            self:submit(v:derive_task("Control-Salt", "Control-Write-Encryption-Key",
                "Control-Read-Encryption-Key"), function(keys)
              self.links.control.hap = hap_mod.new(keys.out, keys["in"])
              log(self, "pair-verify done")
              self:start_rtsp()
            end)
          end)
        end)
      end)
    end)
  end)
end

function Conn:start_rtsp()
  self.state = "setup"
  self.cseq = 0
  self.session_id = (string.unpack("<I4", random.bytes(4)))
  self.dacp_id = hex_id(8)
  self.active_remote = (string.unpack("<I4", random.bytes(4)))
  self.uri = "rtsp://" .. (self.env.local_ip or "0.0.0.0") .. "/" .. self.session_id
  local v = self.verifier
  -- Keys in the order plistlib writes them (sorted).
  self:rtsp("SETUP", nil, bplist.dict({
    { "deviceID", device_id(self.creds.client_id) },
    { "isRemoteControlOnly", true },
    { "macAddress", device_id(self.creds.client_id) },
    { "model", "iPhone10,6" },
    { "name", self.env.name or pairing.DISPLAY_NAME },
    { "osBuildVersion", "18G82" },
    { "osName", "iPhone OS" },
    { "osVersion", "14.7.1" },
    { "sessionUUID", mrp.uuid() },
    { "sourceVersion", "550.10" },
    { "timingProtocol", "None" },
  }), function(reply)
    local port = math.tointeger(reply.eventPort)
    if not port then return self:fail("SETUP gave no event port", true) end
    -- The receiver opens that channel's logic: read/write infos are swapped.
    self:submit(v:derive_task("Events-Salt", "Events-Read-Encryption-Key", "Events-Write-Encryption-Key"),
      function(keys)
        local parser = http.parser()
        local events
        events = self:open("events", port, function()
          events.hap = hap_mod.new(keys.out, keys["in"])
          self:rtsp("RECORD", nil, nil, function() self:setup_data() end)
        end, function(plain) self:on_event_link(events, parser, plain) end)
      end)
  end)
end

-- Requests the Apple TV sends on the event link are answered with 200.
function Conn:on_event_link(l, parser, plain)
  parser:push(plain)
  while true do
    local msg = parser:next()
    if not msg then return end
    if msg.method then
      log(self, "event link: " .. msg.start)
      local headers = { { "Content-Length", 0 }, { "Audio-Latency", 0 } }
      if msg.headers.server then headers[#headers + 1] = { "Server", msg.headers.server } end
      if msg.headers.cseq then headers[#headers + 1] = { "CSeq", msg.headers.cseq } end
      self:write(l, http.response(msg.protocol, 200, "OK", headers))
    end
  end
end

function Conn:setup_data()
  local seed = (string.unpack("<I8", random.bytes(8))) & 0x3FFFFFFFFFFFFFFF
  self:rtsp("SETUP", nil, bplist.dict({
    { "streams", bplist.array({ bplist.dict({
        { "channelID", mrp.uuid() },
        { "clientTypeUUID", "1910A70F-DBC0-4242-AF95-115DB30604E1" },
        { "clientUUID", mrp.uuid() },
        { "controlType", 2 },
        { "seed", seed },
        { "type", 130 },
        { "wantsDedicatedSocket", true },
      }) }) },
  }), function(reply)
    local s = type(reply.streams) == "table" and reply.streams[1]
    local port = s and math.tointeger(s.dataPort)
    if not port then return self:fail("SETUP gave no data port", true) end
    self:submit(self.verifier:derive_task("DataStream-Salt" .. seed, "DataStream-Output-Encryption-Key",
        "DataStream-Input-Encryption-Key"), function(keys)
      self.reader = ds.reader()
      self.send_seqno = 0x100000000 + (string.unpack("<I4", random.bytes(4)))
      local data
      data = self:open("data", port, function()
        data.hap = hap_mod.new(keys.out, keys["in"])
        self:start_mrp()
      end, function(plain) self:on_data(plain) end)
    end)
  end)
end

function Conn:on_data(plain)
  local r = self.reader
  r:push(plain)
  while true do
    local ok, f = pcall(r.next, r)
    if not ok then return self:fail(tostring(f), true) end
    if not f then return end
    if f.type == "sync" then self:write(self.links.data, ds.encode_reply(f.seqno)) end
    local payload = f.payload
    -- Unpack and handle each frame in a callback of its own.
    self:later(0, function()
      for _, raw in ipairs(ds.protobufs(payload)) do self:on_protobuf(raw) end
    end)
  end
end

function Conn:send_raw(protobuf)
  self:write(self.links.data, ds.encode_sync(self.send_seqno, { protobuf }))
end

function Conn:start_mrp()
  self.state = "mrp"
  log(self, "data link up, sending device info")
  self:send_raw(mrp.device_info(self.env.name or pairing.DISPLAY_NAME, self.creds.client_id, nil, mrp.uuid()))
  local id = {}
  self.device_info_wait = id
  self:later(M.TIMEOUT, function()
    if self.device_info_wait == id then self:fail("no device info from the Apple TV", true) end
  end)
end

function Conn:on_protobuf(raw)
  local t = mrp.type_of(raw)
  if t == mrp.TYPE.device_info and self.state == "mrp" then
    self.device_info_wait = nil
    self:send_raw(mrp.set_connection_state())
    self:send_raw(mrp.client_updates_config(nil, mrp.uuid()))
    self.state = "ready"
    log(self, "Now Playing session ready")
    self:feedback()
    if self.env.on_ready then self.env.on_ready() end
    if self.env.on_now_playing then self.env.on_now_playing(self.model:now_playing()) end
    return
  end
  if self.model:handle(raw) and self.state == "ready" and self.env.on_now_playing then
    self.env.on_now_playing(self.model:now_playing())
  end
end

function Conn:feedback()
  self:later(M.FEEDBACK_INTERVAL, function()
    if self.state ~= "ready" then return end
    self:rtsp("POST", "/feedback", nil, function() end)
    self:feedback()
  end)
end

function Conn:send(protobuf)
  if self.state ~= "ready" then return false end
  self:send_raw(protobuf)
  return true
end

return M
