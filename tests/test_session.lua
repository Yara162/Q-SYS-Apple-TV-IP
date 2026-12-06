local t = require("lib.t")
local task = require("task")
local session = require("companion.session")
local opack = require("codec.opack")
local frame = require("codec.frame")
local aead = require("crypto.aead")
local H = t.unhex

-- Session keys and frames captured from an Apple TV 4K on tvOS 27.2.1 with
-- pyatv 0.18.0 (Dec 6, 2026). The keys belonged to that one connection only.
-- Only frames with innocuous contents are kept.
local OUT_KEY = H"bdff5e6573b96c8b549c515a1a14b923b522abb8144472733ca5317a8d54b810"
local IN_KEY = H"e4374cbadb09a775ba06b76c46feaf0939af68a5bebb1774e5c37d72127f94d3"

local captured_out = {
  { n = 1, name = "_touchStart",
    plain = "e4425f694b5f746f7563685374617274425f740a425f63e3475f686569676874360000000000408f40445f74466c08465f7769647468a5425f7831248b",
    frame = "0800004dbf0c9fa55229ce330515d471c9e50f3feadc538e80b69ecfd86075ae56c758427318125bc21c0e2bf052fdec7a481fe3981f95fcfc312aa4427fe532d838b26b83ef41e2f64f436c63be1fa35c" },
  { n = 2, name = "_sessionStart",
    plain = "e4425f694d5f73657373696f6e5374617274425f740a425f63e2455f737276545a636f6d2e6170706c652e747672656d6f74657365727669636573445f73696432f117d4c0425f7831258b",
    frame = "0800005b3008cca58d2bd54ae52272d30076aa41b9c5ace3bf243d9f85abbc8ac5b30c569076e8a23ade3e7585882f889187ba4ff935481cfd665327c3f98d9b25b7563f48f70420b91e030f41e4d7f60e74cf85cb9afd798f38be64c80d73" },
  { n = 10, name = "_hidC Up press",
    plain = "e4425f69455f68696443425f740a425f63e2455f6842745309a109425f78312d8b",
    frame = "08000031eae7db0001d3bbe2361b5d0a6e18b4003aa35d3e41c9e9684cb46de0bd5b61d627ae5e5c51a665ed5ed1fa2c8748ed7b77" },
}

local captured_in = {
  { n = 1, frame = "080000285b4ced2c91c93944d5a3a12d793273e5866ef85ed9ff3dd0469b229f2661844b151383fe29801820",
    check = function(m) t.eq(m._x, 35620); t.eq(m._t, 3); t.eq(m._rT, 0); t.eq(m._c._i, 1) end },
  { n = 2, frame = "0800002e757853c3016e1fb7320f2ae94e549e2df860b579fcea9a1487f3f7badbe22f3f44dba5dca2e088fc9baa4e6de715",
    check = function(m) t.eq(m._x, 35621); t.eq(m._c._sid, 1924543923) end },
  { n = 5, frame = "08000031710b977d05054c590a668abde067cbd9bb7c050960b05b4d7c5daeb6d4092455250ce89446c06ec150ee193b935ebeab19",
    check = function(m) t.eq(m._i, "_iMC"); t.eq(m._t, 1); t.eq(m._c._mcF, 1807) end },
  { n = 6, frame = "0800002b6887cc7ac3e48cbb1de485ddc78fda161bd423bf4da3c70082a19fcf441637c4eefae20471d981d2553da5",
    check = function(m) t.eq(m._x, 35625); t.eq(m._c.state, 3) end },
}

for _, c in ipairs(captured_out) do
  t.test("real Apple TV: outgoing " .. c.name .. " (counter " .. c.n .. ") seals to the captured frame", function()
    local s = session.new(OUT_KEY, IN_KEY, function() end)
    s.out_n = c.n
    t.eq(s:seal_frame(H(c.plain)), H(c.frame))
    t.eq(s.out_n, c.n + 1)
  end)
end

local function split(bytes)
  local r = frame.reader()
  r:push(bytes)
  return r:next()
end

for _, c in ipairs(captured_in) do
  t.test("real Apple TV: incoming frame " .. c.n .. " decrypts and decodes", function()
    local s = session.new(OUT_KEY, IN_KEY, function() end)
    s.in_n = c.n
    local got
    s.on_message = function(m) got = m end
    t.eq(task.sync(s:receive_task(split(H(c.frame)))), true)
    t.ok(got, "message delivered")
    c.check(got)
  end)
end

t.test("a frame with the wrong counter is rejected", function()
  local s = session.new(OUT_KEY, IN_KEY, function() end)
  s.in_n = 2
  local ok = task.sync(s:receive_task(split(H(captured_in[1].frame))))
  t.eq(ok, false)
  t.eq(s.err, "frame failed authentication")
end)

-- A loopback pair: two sessions with swapped keys talking to each other.
local function pair_of_sessions()
  local a_out, b_out = {}, {}
  local a = session.new("A" .. ("\0"):rep(31), "B" .. ("\0"):rep(31), function(b) a_out[#a_out + 1] = b end)
  local b = session.new("B" .. ("\0"):rep(31), "A" .. ("\0"):rep(31), function(x) b_out[#b_out + 1] = x end)
  local function deliver(list, to)
    while #list > 0 do
      local r = frame.reader()
      r:push(table.remove(list, 1))
      task.sync(to:receive_task(r:next()))
    end
  end
  return a, b, function() deliver(a_out, b); deliver(b_out, a) end
end

t.test("request gets its reply once; _em becomes an error", function()
  local a, b, pump = pair_of_sessions()
  b.on_message = function(m)
    if m._t == 2 then
      local reply = opack.dict()
      reply._x = m._x; reply._t = 3
      if m._i == "bad" then reply._em = "Session not found" else reply._c = { ok = true } end
      b:send(reply)
    end
  end
  local replies = {}
  a:request("good", {}, function(m, err) replies[#replies + 1] = { m, err } end)
  a:request("bad", {}, function(m, err) replies[#replies + 1] = { m, err } end)
  t.eq(a:pending(), 2)
  pump()
  t.eq(#replies, 2)
  t.eq(replies[1][1]._c.ok, true)
  t.eq(replies[2][1], nil); t.eq(replies[2][2], "Session not found")
  t.eq(a:pending(), 0)
end)

t.test("events reach on_event handlers", function()
  local a, b, pump = pair_of_sessions()
  local got
  a:on_event("_iMC", function(content) got = content end)
  b:event("_iMC", { _mcF = 1807 })
  pump()
  t.eq(got._mcF, 1807)
end)

t.test("hid builds the _hidC request pyatv sends", function()
  local sent = {}
  local s = session.new(OUT_KEY, IN_KEY, function(b) sent[#sent + 1] = b end)
  local plain
  s.seal_frame = function(self, p) plain = p; return "" end
  s:hid(1, true)
  local m = opack.decode(plain)
  t.eq(m._i, "_hidC"); t.eq(m._t, 2); t.eq(m._c._hidC, 1); t.eq(m._c._hBtS, 1)
  s:hid(1, false)
  t.eq(opack.decode(plain)._c._hBtS, 2)
end)

t.test("a 3.5 KB incoming frame decrypts within the cap", function()
  local a, b = pair_of_sessions()
  local frames = {}
  b.write = function(x) frames[#frames + 1] = x end
  local big = {}
  for i = 1, 117 do big["com.example.app" .. i] = "Application " .. i end
  local msg = opack.dict(); msg._x = 7; msg._t = 3; msg._c = big
  b:send(msg)
  local got
  a.on_message = function(m) got = m end
  local _, _, largest = t.capped(a:receive_task(split(frames[1])))
  t.eq(got._c["com.example.app5"], "Application 5")
  t.ok(largest < 150000, "largest " .. largest)
end)
