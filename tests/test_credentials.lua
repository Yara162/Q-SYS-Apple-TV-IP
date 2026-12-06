local t = require("lib.t")
local credentials = require("companion.credentials")
local random = require("runtime.random")

-- Made-up values in pyatv's format (ltpk:ltsk:atv_id:client_id, all hex).
local LTPK = ("11"):rep(32)
local LTSK = ("22"):rep(32)
local ATV_ID = t.hex("5D797FD3-3538-427E-A47B-A32FC6CF3A6A")
local CLIENT_ID = t.hex("0a0b0c0d-1111-2222-3333-444455556666")
local STRING = LTPK .. ":" .. LTSK .. ":" .. ATV_ID .. ":" .. CLIENT_ID

t.test("parse and format round-trip a pyatv credential string", function()
  local c = credentials.parse(STRING)
  t.eq(c.ltpk, t.unhex(LTPK))
  t.eq(c.ltsk, t.unhex(LTSK))
  t.eq(c.atv_id, "5D797FD3-3538-427E-A47B-A32FC6CF3A6A")
  t.eq(c.client_id, "0a0b0c0d-1111-2222-3333-444455556666")
  t.eq(credentials.format(c), STRING)
end)

t.test("surrounding whitespace is ignored", function()
  t.ok(credentials.parse("  " .. STRING .. "\n"))
end)

local bad = {
  { "three fields", LTPK .. ":" .. LTSK .. ":" .. ATV_ID },
  { "odd hex", LTPK .. ":" .. LTSK .. "a:" .. ATV_ID .. ":" .. CLIENT_ID },
  { "non-hex", LTPK .. ":" .. LTSK .. ":zz:" .. CLIENT_ID },
  { "31-byte ltpk", ("11"):rep(31) .. ":" .. LTSK .. ":" .. ATV_ID .. ":" .. CLIENT_ID },
  { "empty", "" },
}
for _, case in ipairs(bad) do
  t.test("parse rejects " .. case[1], function()
    local c, err = credentials.parse(case[2])
    t.eq(c, nil); t.ok(type(err) == "string")
  end)
end

t.test("random accepts a binary source", function()
  random.set_source(function(n) return ("\7"):rep(n) end)
  t.eq(random.bytes(4), "\7\7\7\7")
end)

t.test("random unhexes a hex source", function()
  random.set_source(function(n) return ("ab"):rep(n) end)
  t.eq(random.bytes(3), "\171\171\171")
end)

t.test("random rejects a short source", function()
  random.set_source(function() return "\1\2\3" end)
  t.ok(not pcall(random.bytes, 4))
  random.set_source(nil)
end)

t.test("random has a working default source on this platform", function()
  local a, b = random.bytes(16), random.bytes(16)
  t.eq(#a, 16); t.ok(a ~= b)
end)
