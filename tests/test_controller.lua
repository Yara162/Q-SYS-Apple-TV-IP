local t = require("lib.t")
local fake = require("qsys.fake")
local controller = require("plugin.controller")
local frame = require("codec.frame")
local opack = require("codec.opack")
local tlv8 = require("codec.tlv8")
local mdns_vectors = dofile("tests/vectors/mdns.lua")
local H = t.unhex

local VALID_CREDS = ("11"):rep(32) .. ":" .. ("22"):rep(32) .. ":" .. t.hex("ATV") .. ":" .. t.hex("0a0b0c0d-1111-2222-3333-444455556666")

local function start(opts)
  local env = fake.env({ net = "manual", properties = { ["Debug Output"] = "On" } })
  env.io = nil -- no file storage in unit tests
  for k, v in pairs(opts or {}) do env.Controls[k].String = v end
  controller.start(env)
  return env
end

local function logged(env, pattern)
  for _, line in ipairs(env.log) do if line:find(pattern) then return true end end
  return false
end

t.test("no credentials: Not paired, and nothing is sent", function()
  local env = start({ DeviceName = "Living Room" })
  env.run(nil, 5)
  t.eq(env.Controls.Status.String, "Not paired")
  t.eq(env.Controls.Status.Value, controller.STATUS.COMPROMISED)
  t.eq(#env.sockets, 0)
end)

t.test("malformed credentials: Credentials invalid", function()
  local env = start({ DeviceName = "Living Room", Credentials = "not-a-credential" })
  env.run(nil, 5)
  t.eq(env.Controls.Status.String, "Credentials invalid")
end)

t.test("a button press while not connected sends nothing and is logged", function()
  local env = start({ DeviceName = "Living Room" })
  env.run(nil, 5)
  env.press("Up"); env.release("Up")
  t.eq(#env.sockets, 0)
  t.ok(logged(env, "Up ignored: not connected"))
end)

local function discover_and_connect(env)
  env.run(function() return #env.udps > 0 and #env.udps[1].sent > 0 end, 5)
  local q = env.udps[1].sent[1]
  t.eq(q.port, 5353)
  env.udps[1]:deliver(H(mdns_vectors[2].packed), "10.0.5.118", 5353)
  t.eq(#env.sockets, 1)
  local sock = env.sockets[1]
  t.eq(sock.host, "10.0.5.118"); t.eq(sock.port, 49153)
  t.eq(sock.ReconnectTimeout, 0)
  return sock
end

t.test("discovery by name over multicast leads to a TCP connect and PV_Start", function()
  local env = start({ DeviceName = "Living Room", Credentials = VALID_CREDS })
  local sock = discover_and_connect(env)
  t.eq(env.udps[1].sent[1].ip, "224.0.0.251")
  sock:event("Connected")
  env.run(function() return #sock.written > 0 end, 5)
  local r = frame.reader()
  r:push(sock.written[1])
  local ty, _, payload = r:next()
  t.eq(ty, frame.T.pv_start)
  local msg = opack.decode(payload)
  t.eq(msg._auTy, 4)
  t.eq(#tlv8.decode(msg._pd.data)[3], 32)
  t.eq(env.Controls.Status.String, "Connecting…")
end)

t.test("an IP address sends the mDNS query straight to that Apple TV", function()
  local env = start({ IPAddress = "10.0.5.118", Credentials = VALID_CREDS })
  env.run(function() return #env.udps > 0 and #env.udps[1].sent > 0 end, 5)
  t.eq(env.udps[1].sent[1].ip, "10.0.5.118")
end)

t.test("Apple TV not found after the discovery tries", function()
  local env = start({ DeviceName = "Nowhere", Credentials = VALID_CREDS })
  env.run(function() return env.Controls.Status.String == "Apple TV not found" end, 30)
  t.eq(env.Controls.Status.Value, controller.STATUS.NOT_PRESENT)
end)

t.test("a dropped connection retries after 2 s with a fresh discovery", function()
  local env = start({ DeviceName = "Living Room", Credentials = VALID_CREDS })
  local sock = discover_and_connect(env)
  sock:event("Connected")
  sock:event("Closed")
  t.eq(env.Controls.Status.String, "Connection lost, retrying in 2s")
  t.eq(env.Controls.Status.Value, controller.STATUS.FAULT)
  local before = #env.udps[1].sent
  env.run(function() return #env.udps[1].sent > before end, 10)
  t.ok(#env.udps[1].sent > before, "re-discovery started")
end)

t.test("Pair connects and sends PS_Start; Unpair clears the credentials", function()
  local env = start({ DeviceName = "Living Room", Credentials = VALID_CREDS })
  env.run(nil, 1)
  env.trigger("Pair")
  env.run(function() return #env.udps[1].sent > 0 end, 5)
  env.udps[1]:deliver(H(mdns_vectors[2].packed), "10.0.5.118", 5353)
  local sock = env.sockets[#env.sockets]
  sock:event("Connected")
  local r = frame.reader()
  r:push(sock.written[1])
  t.eq(r:next(), frame.T.ps_start)
  env.trigger("Unpair")
  t.eq(env.Controls.Credentials.String, "")
  t.eq(env.Controls.Status.String, "Not paired")
end)

t.test("no callback comes near the Core's cap", function()
  local env = start({ DeviceName = "Living Room", Credentials = VALID_CREDS })
  local sock = discover_and_connect(env)
  sock:event("Connected")
  env.run(function() return #sock.written > 0 end, 5)
  t.ok(env.max_callback < 150000, "largest callback " .. env.max_callback)
end)

t.test("closing a socket never assigns nil to a Q-SYS callback", function()
  local env = start({ DeviceName = "Living Room", Credentials = VALID_CREDS })
  local sock = discover_and_connect(env)
  sock:event("Connected")
  env.trigger("Pair") -- resets the connection, closing the socket
  t.ok(not logged(env, "CALLBACK ERROR"), table.concat(env.log, "\n"))
end)

t.test("app buttons, track and volume keys are ignored while not connected", function()
  local env = fake.env({ net = "manual", properties = { ["Debug Output"] = "On", ["App Buttons"] = 3 } })
  env.io = nil
  env.Controls.DeviceName.String = "Living Room"
  controller.start(env)
  env.run(nil, 5)
  env.trigger("App01Launch")
  env.trigger("Next")
  env.press("VolumeUp"); env.release("VolumeUp")
  t.eq(#env.sockets, 0)
  t.ok(logged(env, "app 1 ignored: not connected"))
  t.ok(logged(env, "Next ignored: not connected"))
  t.ok(logged(env, "VolumeUp ignored: not connected"))
  t.eq(env.Controls.App01Select.Choices[1], "-")
end)

t.test("50 app rows and a 117-app list stay well inside the Core's cap", function()
  local env = fake.env({ net = "manual", properties = { ["Debug Output"] = "On", ["App Buttons"] = 50 } })
  env.io = nil
  env.Controls.DeviceName.String = "Living Room"
  controller.start(env)
  env.run(nil, 5)
  -- Feed the app list through the same path the session reply takes.
  local apps = require("plugin.apps")
  local a = apps.new(50)
  local list = {}
  for i = 1, 117 do list[i] = { "com.example.app" .. i, "App " .. i } end
  local count = 0
  debug.sethook(function() count = count + 1000 end, "", 1000)
  a:set_list(list); a:prefill(); local choices = a:choices()
  for i = 1, 50 do local s = a:slot(i); env.Controls[string.format("App%02dSelect", i)].Choices = choices end
  debug.sethook()
  t.ok(count < 50000, "app list handling took " .. count .. " instructions")
  t.eq(a:slot(50).name, "App 50")
  t.ok(env.max_callback < 150000, "largest callback " .. env.max_callback)
end)

t.test("with an IP set, a wrong Device name still connects and is replaced by the real name", function()
  local env = start({ IPAddress = "10.0.5.118", DeviceName = "Wrong Name", Credentials = VALID_CREDS })
  env.run(function() return #env.udps > 0 and #env.udps[1].sent > 0 end, 5)
  env.udps[1]:deliver(H(mdns_vectors[2].packed), "10.0.5.118", 5353)
  t.eq(#env.sockets, 1, "connects")
  t.eq(env.Controls.DeviceName.String, "Living Room")
end)

t.test("credentials stay keyed by IP when Device name changes", function()
  local env = fake.env({ net = "manual", properties = { ["Debug Output"] = "On" } })
  local written = {}
  env.io = { open = function(path, mode)
    if mode == "w" then
      return { write = function(_, s) written[path] = s end, close = function() end }
    end
    return nil
  end }
  env.Controls.IPAddress.String = "10.0.5.118"
  env.Controls.DeviceName.String = "Anything"
  controller.start(env)
  env.run(nil, 2)
  env.set("Credentials", VALID_CREDS)
  t.ok(written["media/AppleTV-IP/10_0_5_118.txt"], "saved under the IP")
end)

t.test("Pair pressed before the startup connect is not cut off by it", function()
  local env = start({ DeviceName = "Living Room" })
  env.trigger("Pair")
  env.run(nil, 2)
  t.ok(env.Controls.Status.String:find("^Discovering") or env.Controls.Status.String:find("^Pairing"),
    env.Controls.Status.String)
  t.ok(env.Controls.Status.String ~= "Not paired")
end)
