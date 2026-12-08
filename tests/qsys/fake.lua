-- A fake Q-SYS runtime for tests: Controls, Properties, Timer, TcpSocket and
-- UdpSocket, with the Core's execution cap simulated on every callback.
--
--   local env = fake.env({ net = "manual" | "real", properties = {...} })
--   env.Controls.Name: .String .Value .Boolean .Position .EventHandler .Choices
--   env.set(name, string)          set a Text control and fire its handler
--   env.press(name) / env.release(name)  for Momentary buttons
--   env.trigger(name)              for Trigger buttons
--   env.run(until_fn, max_seconds) run timer callbacks (and, with net =
--                                  "real", socket events) until until_fn()
--                                  is true; returns true, or false on timeout
--   env.sockets / env.udps         sockets the code under test created
--   env.max_callback               largest callback seen, in instructions
--   env.log                        printed lines
--
-- net = "manual": tests drive sockets by hand with sock:event(name, err),
-- sock:deliver(bytes) and udp:deliver(data, address, port).
-- net = "real": sockets use LuaSocket for the end-to-end test.

local M = {}

M.CAP = 200000

-- Q-SYS rejects anything but a function for socket callbacks: assigning
-- nil to EventHandler raises "bad argument for callback (function expected)".
local function strict_callbacks(obj, keys)
  local callbacks = {}
  return setmetatable(obj, {
    __index = function(_, k) return callbacks[k] end,
    __newindex = function(t, k, v)
      if keys[k] then
        if type(v) ~= "function" then error("bad argument for callback' (function expected)", 2) end
        callbacks[k] = v
      else
        rawset(t, k, v)
      end
    end,
  })
end

local function control(name)
  return { Name = name, String = "", Value = 0, Boolean = false, Position = 0 }
end

function M.env(opts)
  opts = opts or {}
  local env = { log = {}, sockets = {}, udps = {}, max_callback = 0 }
  local now = 0
  local timers = {}
  local seq = 0

  local real = opts.net == "real"
  local socket = real and require("socket") or nil
  local clock = real and socket.gettime or function() return now end

  -- Run fn as one Q-SYS callback under the simulated cap.
  local function callback(fn, ...)
    local count = 0
    local function hook()
      count = count + 1000
      if count == 130000 and os.getenv("TRACE_BIG_CALLBACKS") then
        io.stderr:write("BIG CALLBACK:\n", debug.traceback("", 2), "\n")
      end
      if count >= M.CAP then error("Max execution limits exceeded (simulated)") end
    end
    debug.sethook(hook, "", 1000)
    local ok, err = pcall(fn, ...)
    debug.sethook()
    if count > env.max_callback then env.max_callback = count end
    if not ok then
      env.log[#env.log + 1] = "CALLBACK ERROR: " .. tostring(err)
      if opts.on_error then opts.on_error(err) end
    end
  end
  env.callback = callback

  env.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    local line = table.concat(parts, "\t")
    env.log[#env.log + 1] = line
    if opts.echo then io.stdout:write(line, "\n") end
  end

  -- Controls ---------------------------------------------------------------
  env.Controls = setmetatable({}, {
    __index = function(t, k)
      local c = control(k)
      rawset(t, k, c)
      return c
    end,
  })
  function env.set(name, s)
    local c = env.Controls[name]
    c.String = s
    if c.EventHandler then callback(c.EventHandler, c) end
  end
  local function button(name, on)
    local c = env.Controls[name]
    c.Boolean, c.Value, c.Position = on, on and 1 or 0, on and 1 or 0
    if c.EventHandler then callback(c.EventHandler, c) end
  end
  function env.set_value(name, v)
    local c = env.Controls[name]
    c.Value, c.Position, c.String = v, v, tostring(v)
    if c.EventHandler then callback(c.EventHandler, c) end
  end
  function env.press(name) button(name, true) end
  function env.release(name) button(name, false) end
  function env.trigger(name) button(name, true) end

  env.Properties = {}
  for k, v in pairs(opts.properties or {}) do env.Properties[k] = { Value = v } end

  -- Timer --------------------------------------------------------------------
  env.Timer = {
    CallAfter = function(fn, delay)
      seq = seq + 1
      timers[#timers + 1] = { at = clock() + (delay or 0), seq = seq, fn = fn }
    end,
  }

  -- TcpSocket ----------------------------------------------------------------
  local Events = { Connected = "Connected", Reconnect = "Reconnect", Data = "Data",
    Closed = "Closed", Error = "Error", Timeout = "Timeout" }
  env.TcpSocket = { Events = Events }

  function env.TcpSocket.New()
    local s = strict_callbacks({ buffer = "", written = {}, connected = false, ReconnectTimeout = 5 },
      { EventHandler = true, Connected = true, Reconnect = true, Data = true, Closed = true, Error = true, Timeout = true })
    env.sockets[#env.sockets + 1] = s
    function s:Connect(host, port)
      self.host, self.port = host, port
      if real then
        local conn = socket.tcp()
        conn:settimeout(2)
        local ok, err = conn:connect(host, port)
        if not ok then
          env.Timer.CallAfter(function() s:event("Error", err) end, 0)
          return
        end
        conn:settimeout(0)
        self.conn = conn
        env.Timer.CallAfter(function() s:event("Connected") end, 0)
      end
    end
    function s:event(name, err)
      if name == "Connected" then self.connected = true end
      if name == "Closed" or name == "Error" or name == "Timeout" then self.connected = false end
      if self.EventHandler then callback(self.EventHandler, self, Events[name], err) end
    end
    s.BufferLength = 0
    function s:deliver(bytes)
      self.buffer = self.buffer .. bytes
      self.BufferLength = #self.buffer
      self:event("Data")
    end
    function s:Read(n)
      local out = self.buffer:sub(1, n)
      self.buffer = self.buffer:sub(n + 1)
      self.BufferLength = #self.buffer
      return out
    end
    function s:Write(data)
      if not self.connected then error("socket is not connected") end
      self.written[#self.written + 1] = data
      if self.conn then self.conn:send(data) end
    end
    function s:Disconnect()
      self.connected = false
      if self.conn then self.conn:close(); self.conn = nil end
    end
    return s
  end

  -- UdpSocket ----------------------------------------------------------------
  env.UdpSocket = {}
  function env.UdpSocket.New()
    local u = strict_callbacks({ sent = {} }, { Data = true, EventHandler = true })
    env.udps[#env.udps + 1] = u
    function u:Open(ip, port)
      if real then
        self.conn = socket.udp()
        self.conn:setsockname(ip or "127.0.0.1", port or 0)
        self.conn:settimeout(0)
      end
    end
    function u:Send(ip, port, data)
      self.sent[#self.sent + 1] = { ip = ip, port = port, data = data }
      if self.conn then self.conn:sendto(data, ip, port) end
    end
    function u:deliver(data, address, port)
      if self.Data then callback(self.Data, self, { Data = data, Address = address, Port = port }) end
    end
    function u:JoinMulticast() end
    function u:Close() if self.conn then self.conn:close(); self.conn = nil end end
    return u
  end

  -- Poll real sockets once; returns true if anything happened.
  local function poll(timeout)
    local reads, owners = {}, {}
    for _, s in ipairs(env.sockets) do
      if s.conn then reads[#reads + 1] = s.conn; owners[s.conn] = s end
    end
    for _, u in ipairs(env.udps) do
      if u.conn then reads[#reads + 1] = u.conn; owners[u.conn] = u end
    end
    if #reads == 0 then
      if timeout > 0 then socket.sleep(timeout) end
      return false
    end
    local ready = socket.select(reads, nil, timeout)
    local any = false
    for _, c in ipairs(ready) do
      local o = owners[c]
      if o and o.written then
        local data, err, partial = c:receive(65536)
        data = data or partial
        if data and #data > 0 then
          any = true
          o:deliver(data)
        elseif err == "closed" then
          any = true
          o.conn:close(); o.conn = nil
          o:event("Closed")
        end
      elseif o then
        local data, ip, port = c:receivefrom()
        if data then any = true; o:deliver(data, ip, port) end
      end
    end
    return any
  end

  -- Run timers (and real socket events) until until_fn() or max_seconds.
  function env.run(until_fn, max_seconds)
    local deadline = clock() + (max_seconds or 60)
    while true do
      if until_fn and until_fn() then return true end
      table.sort(timers, function(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.seq < b.seq
      end)
      local nxt = timers[1]
      if real then
        local wait = nxt and math.max(0, nxt.at - clock()) or 0.05
        if poll(math.min(wait, 0.05)) then goto continue end
        nxt = timers[1]
        if nxt and nxt.at <= clock() then
          table.remove(timers, 1)
          callback(nxt.fn)
        end
        if clock() > deadline then return false end
      else
        if not nxt then return until_fn == nil end
        if nxt.at > deadline then return false end
        table.remove(timers, 1)
        if nxt.at > now then now = nxt.at end
        callback(nxt.fn)
      end
      ::continue::
    end
  end

  function env.now() return clock() end

  return env
end

return M
