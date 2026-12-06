local t = require("lib.t")
local srp = require("crypto.srp")
local vectors = dofile("tests/vectors/srp.lua")
local H = t.unhex

for i, v in ipairs(vectors) do
  local name = string.format("srptools transcript %d%s", i, v.note and (" (" .. v.note .. ")") or "")
  t.test(name, function()
    local c = srp.client("Pair-Setup", v.pin, H(v.a))
    t.eq(c:public_key(), H(v.A), "A")
    local m1, err = c:process(H(v.B), H(v.salt))
    t.eq(err, nil, "process error")
    t.eq(m1, H(v.M1), "M1")
    t.eq(c.K, H(v.K), "K")
    t.eq(c:verify_server(H(v.M2)), true, "M2 accepted")
  end)
end

local v = vectors[1]

t.test("verify_server rejects a modified M2", function()
  local c = srp.client("Pair-Setup", v.pin, H(v.a))
  c:process(H(v.B), H(v.salt))
  local m2 = H(v.M2)
  t.eq(c:verify_server(string.char(m2:byte(1) ~ 1) .. m2:sub(2)), false)
end)

t.test("verify_server is false before process", function()
  t.eq(srp.client("Pair-Setup", v.pin, H(v.a)):verify_server(H(v.M2)), false)
end)

t.test("wrong PIN gives a different M1", function()
  local c = srp.client("Pair-Setup", "0000", H(v.a))
  t.ok(c:process(H(v.B), H(v.salt)) ~= H(v.M1))
end)

t.test("process rejects B = 0 and B >= N", function()
  local c = srp.client("Pair-Setup", v.pin, H(v.a))
  local m1, err = c:process(("\0"):rep(384), H(v.salt))
  t.eq(m1, nil); t.eq(err, "invalid B")
  m1, err = c:process(srp.N, H(v.salt))
  t.eq(m1, nil); t.eq(err, "invalid B")
  m1, err = c:process(("\255"):rep(384), H(v.salt))
  t.eq(m1, nil); t.eq(err, "invalid B")
end)

t.test("process passes step through to the exponentiation", function()
  local calls = 0
  local c = srp.client("Pair-Setup", v.pin, H(v.a))
  t.eq(c:process(H(v.B), H(v.salt), function() calls = calls + 1 end), H(v.M1))
  t.ok(calls > 10, "step called " .. calls .. " times")
end)

t.test("client setup and process fit the Core's execution cap", function()
  local c, s1, l1 = t.capped(srp.client, "Pair-Setup", v.pin, H(v.a))
  local m1, s2, l2 = t.capped(function() return c:process(H(v.B), H(v.salt)) end)
  t.eq(m1, H(v.M1))
  t.ok(l1 < 150000 and l2 < 150000, "largest slices " .. l1 .. ", " .. l2)
  print("      srp client: " .. s1 .. " slices, process: " .. s2 .. " slices")
end)
