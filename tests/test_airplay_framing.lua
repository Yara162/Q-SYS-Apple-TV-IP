local t = require("lib.t")
local task = require("task")
local hap = require("airplay.hap")
local ds = require("airplay.datastream")
local H = t.unhex

local PB, DS = {}, {}
for _, v in ipairs(dofile("tests/vectors/protobuf.lua")) do PB[v.kind] = H(v.packed) end
for _, v in ipairs(dofile("tests/vectors/datastream.lua")) do DS[v.kind] = v end

-- tvOS 27.2.1 capture, data stream channel (keys from the session's HKDF).
local CAP_IN_KEY = H("34fba58f1bb5de4e300b7a54d158339b128676a8bcc787fc827dd28d784c7fa5")
local CAP_IN = H("4a006a0e90d77d73e678bbedc2d1250f847b6fde98da0a18c8427a89968467f405af57de3f457ce0"
  .. "08277f8c8ec858e29bccbfefa9ba3f02eaa4a0672239433d3164fd1b8c195abe7e9439283b5890b19d1364d1"
  .. "00a901c8ea08e85e")
local CAP_OUT_KEY = H("5bef85a548d242b03e617774509c5eb5b5a1f013a6863ba199958cb872e88efa")
local CAP_OUT = H("200022ad3b31b031e80e8718afc8a05dc06158fb9ff87b068221e9f973af78739862ec9dc58cc2"
  .. "b816c0b13c964786163ff9")

t.test("captured incoming block decrypts to a rply frame", function()
  local h = hap.new(("\0"):rep(32), CAP_IN_KEY)
  local plain = task.sync(h:receive_task(CAP_IN))
  t.eq(#plain, 74)
  local r = ds.reader()
  r:push(plain)
  local f = r:next()
  t.eq(f.type, "rply")
  t.eq(f.seqno, 0x19fb99e48)
  t.eq(#f.payload, 42)
  t.eq(#ds.protobufs(f.payload), 0)
  t.eq(r:next(), nil)
end)

t.test("captured outgoing reply seals byte-identical at counter 1", function()
  local h = hap.new(CAP_OUT_KEY, ("\0"):rep(32))
  h.out_n = 1
  t.eq(t.hex(h:seal(ds.encode_reply(0xae5fa15bdb55c7ae))), t.hex(CAP_OUT))
end)

t.test("HAP seal splits into 1024-byte blocks like pyatv", function()
  local v = DS.hap
  local h = hap.new(H(v.key), ("\0"):rep(32))
  t.eq(t.hex(h:seal(H(v.plain))), t.hex(H(v.packed)))
  t.eq(h.out_n, 3)
end)

t.test("HAP receive buffers partial blocks and keeps counters in order", function()
  local v = DS.hap
  local h = hap.new(("\0"):rep(32), H(v.key))
  local sealed = H(v.packed)
  local got = {}
  for _, cut in ipairs({ 1, 700, 1043, 1044, 2000, #sealed }) do
    local prev = got.pos or 0
    got[#got + 1] = task.sync(h:receive_task(sealed:sub(prev + 1, cut)))
    got.pos = cut
  end
  t.eq(table.concat(got), H(v.plain))
  t.eq(h:buffered(), 0)
  t.eq(h.in_n, 3)
end)

t.test("HAP receive of a tampered block yields false", function()
  local v = DS.hap
  local h = hap.new(("\0"):rep(32), H(v.key))
  local sealed = H(v.packed)
  local bad = sealed:sub(1, 10) .. string.char(sealed:byte(11) ~ 1) .. sealed:sub(12)
  t.eq(task.sync(h:receive_task(bad)), false)
end)

t.test("HAP receive of a 10 KB message runs within the cap", function()
  local key = ("k"):rep(32)
  local plain = ("p"):rep(10240)
  local sealed = hap.new(key, key):seal(plain)
  local h = hap.new(key, key)
  local out = t.capped(h:receive_task(sealed))
  t.eq(out, plain)
end)

t.test("encode_sync and encode_reply match pyatv", function()
  t.eq(t.hex(ds.encode_sync(DS.sync.seqno_lua, { PB.seek })), DS.sync.packed)
  t.eq(t.hex(ds.encode_reply(DS.reply.seqno_lua)), DS.reply.packed)
end)

for _, kind in ipairs({ "sync", "sync2", "bare" }) do
  t.test("reader splits pyatv frame '" .. kind .. "' into its protobufs", function()
    local v = DS[kind]
    local r = ds.reader()
    local bytes = H(v.packed)
    r:push(bytes:sub(1, 20))
    t.eq(r:next(), nil)
    r:push(bytes:sub(21) .. H(DS.reply.packed))
    local f = r:next()
    t.eq(f.type, "sync"); t.eq(f.command, "comm"); t.eq(f.seqno, v.seqno_lua)
    local msgs = ds.protobufs(f.payload)
    t.eq(#msgs, #v.msgs_lua)
    for i, name in ipairs(v.msgs_lua) do t.eq(t.hex(msgs[i]), t.hex(PB[name])) end
    local reply = r:next()
    t.eq(reply.type, "rply"); t.eq(reply.command, ""); t.eq(#reply.payload, 0)
    t.eq(r:next(), nil)
  end)
end

t.test("HAP seal_task matches seal and keeps counters", function()
  local v = DS.hap
  local h = hap.new(H(v.key), ("\0"):rep(32))
  local a = h:seal_task(H(v.plain):sub(1, 1500))
  local b = h:seal_task(H(v.plain):sub(1501))
  t.eq(t.hex(task.sync(a) .. task.sync(b)), t.hex(hap.new(H(v.key), ("\0"):rep(32)):seal(H(v.plain):sub(1, 1500)) ..
    (function() local x = hap.new(H(v.key), ("\0"):rep(32)); x.out_n = 2; return x:seal(H(v.plain):sub(1501)) end)()))
end)
