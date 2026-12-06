local t = require("lib.t")
local opack = require("codec.opack")
local vectors = dofile("tests/vectors/opack.lua")
local H = t.unhex

local function B(h) return opack.bytes(H(h)) end
local function U(h) return H(h) end
local function D(pairs_)
  local d = opack.dict()
  for _, kv in ipairs(pairs_) do d[kv[1]] = kv[2] end
  return d
end

for i, v in ipairs(vectors) do
  local value = v.value_lua(opack, B, D, U)
  local label = string.format("vector %d (%s)", i, v.packed:sub(1, 16))
  t.test(label .. " encode", function()
    t.eq(opack.encode(value), H(v.packed_norefs))
  end)
  t.test(label .. " decode pyatv bytes, re-encode", function()
    local decoded, rest = opack.decode(H(v.packed))
    t.ok(decoded ~= nil, "decode failed: " .. tostring(rest))
    t.eq(rest, "")
    t.eq(opack.encode(decoded), H(v.packed_norefs))
  end)
end

t.test("decoded _hidC request exposes fields", function()
  local msg = opack.decode(H(vectors[1].packed))
  t.eq(msg._i, "_hidC"); t.eq(msg._t, 2); t.eq(msg._x, 123)
  t.eq(msg._c._hidC, 6); t.eq(msg._c._hBtS, 1)
  t.eq(opack.kind(msg), "dict")
end)

t.test("decoded dict keeps key order", function()
  local msg = opack.decode(H(vectors[1].packed))
  local keys = {}
  for k in opack.pairs(msg) do keys[#keys + 1] = k end
  t.eq(table.concat(keys, ","), "_i,_t,_x,_c")
end)

t.test("decode returns unconsumed bytes", function()
  local v, rest = opack.decode("\9\10\11")
  t.eq(v, 1); t.eq(rest, "\10\11")
end)

t.test("plain Lua tables: sequence is an array, other is a dict with sorted keys", function()
  t.eq(opack.encode({ 1, 2 }), "\xD2\9\10")
  t.eq(opack.encode({ b = 1, a = 2 }), "\xE2\x41a\10\x41b\9")
  t.eq(opack.encode({}), "\xE0")
  t.eq(opack.encode(opack.array({})), "\xD0")
end)

t.test("kinds of decoded values", function()
  t.eq(opack.kind(opack.decode("\4")), "null")
  t.eq(opack.kind(opack.decode("\1")), "bool")
  t.eq(opack.kind(opack.decode("\9")), "int")
  t.eq(opack.kind(opack.decode("\x41a")), "string")
  t.eq(opack.kind(opack.decode("\x71\0")), "bytes")
  t.eq(opack.decode("\x71\0").data, "\0")
  t.eq(opack.kind(opack.decode("\xD0")), "array")
end)

t.test("non-minimal integers round-trip as sized", function()
  local v = opack.decode("\x31\5\0")
  t.eq(opack.int(v), 5)
  t.eq(opack.encode(v), "\x31\5\0")
end)

t.test("float32 decodes", function()
  t.eq(opack.decode("\x35" .. string.pack("<f", 1.5)), 1.5)
end)

t.test("negative integers encode as 8-byte two's complement", function()
  t.eq(opack.encode(-1), "\x33" .. ("\xff"):rep(8))
  t.eq(opack.decode(opack.encode(-1)), -1)
end)

t.test("back-references resolve to earlier values", function()
  -- [ "abc", ref 0 ]
  local v = opack.decode("\xD2\x43abc\xA0")
  t.eq(v[1], "abc"); t.eq(v[2], "abc")
  -- C1 with a 1-byte index
  v = opack.decode("\xD2\x43abc\xC1\0")
  t.eq(v[2], "abc")
end)

local bad = {
  { "truncated string length", "\x61" },
  { "truncated string body", "\x45ab" },
  { "unknown tag 0x99", "\x99" },
  { "unknown tag 0xF0", "\xF0" },
  { "dict missing value", "\xE1\x41a" },
  { "endless list without terminator", "\xDF\9\9" },
  { "reference to unknown index", "\xA5" },
  { "truncated uuid", "\5\1\2" },
  { "empty input", "" },
}
for _, case in ipairs(bad) do
  t.test("decode rejects " .. case[1], function()
    local v, err = opack.decode(case[2])
    t.eq(v, nil); t.ok(type(err) == "string", "error message")
  end)
end
