-- Core check: runs each primitive against a known answer and times it.
-- Built into dist/core-check.lua by tools/build_core_check.sh. Paste that
-- file into a Control Script component on the Core and watch the debug
-- output. Long steps run inside a coroutine resumed by Timer.CallAfter, so
-- the script stays responsive. Also runs under plain Lua 5.3 (no Timer).

local sha512 = require("crypto.sha512")
local hkdf = require("crypto.hkdf")
local aead = require("crypto.aead")
local x25519 = require("crypto.x25519")
local ed25519 = require("crypto.ed25519")
local srp = require("crypto.srp")
local opack = require("codec.opack")
local srp_v = require("vectors.srp")[1]
local opack_v = require("vectors.opack")[1]

local function unhex(h)
  return (h:gsub("%s", ""):gsub("..", function(b) return string.char(tonumber(b, 16)) end))
end
local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local clock = os.clock or os.time
local results, failures = {}, 0

local function check(name, cond)
  if not cond then failures = failures + 1 end
  print((cond and "PASS  " or "FAIL  ") .. name)
end

local function timed(name, n, fn)
  local start = clock()
  local value
  for _ = 1, n do value = fn() end
  local ms = (clock() - start) / n * 1000
  results[#results + 1] = string.format("| %s | %.2f |", name, ms)
  return value
end

local steps = {
  function()
    print(string.format("Lua version: %s, integer size: %d bits, native SHA-512: %s",
      _VERSION, math.maxinteger == 0x7fffffffffffffff and 64 or 32, tostring(sha512.native)))
    local d = timed("SHA-512, 1 KB", 20, function() return sha512.digest(("a"):rep(1024)) end)
    check("SHA-512", hex(sha512.digest("abc")):sub(1, 16) == "ddaf35a193617aba")
    check("HMAC-SHA-512", hex(sha512.hmac("Jefe", "what do ya want for nothing?")):sub(1, 16) == "164b7a7bfcf819e2")
    local _ = d
  end,
  function()
    local k = timed("HKDF session key", 20, function() return hkdf.key("", "ClientEncrypt-main", ("k"):rep(32)) end)
    check("HKDF", #k == 32)
  end,
  function()
    local key = ("k"):rep(32)
    local sealed = timed("AEAD seal, 64 B (key press frame)", 20,
      function() return aead.seal(key, aead.counter_nonce(1), ("p"):rep(64), "\8\0\0\80") end)
    check("AEAD round trip", aead.open(key, aead.counter_nonce(1), sealed, "\8\0\0\80") == ("p"):rep(64))
    check("AEAD rejects tampering", aead.open(key, aead.counter_nonce(2), sealed, "\8\0\0\80") == nil)
  end,
  function()
    local a, b = ("a"):rep(32), ("b"):rep(32)
    local shared = timed("X25519 public key + shared secret", 2,
      function() return x25519.shared(a, x25519.public_key(b)) end)
    check("X25519 agreement", shared == x25519.shared(b, x25519.public_key(a)))
  end,
  function()
    local seed = unhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
    local sig = timed("Ed25519 sign", 1, function() return ed25519.sign(seed, "") end)
    check("Ed25519 sign (RFC 8032 test 1)", hex(sig):sub(1, 16) == "e5564300c360ac72")
    local ok = timed("Ed25519 verify", 1, function() return ed25519.verify(ed25519.public_key(seed), "", sig) end)
    check("Ed25519 verify", ok == true)
  end,
  function()
    local c = timed("SRP client setup (A = g^a)", 1,
      function() return srp.client("Pair-Setup", srp_v.pin, unhex(srp_v.a)) end)
    -- Count compute time only: pause the clock while yielded to the Core.
    local active, since, yields = 0, clock(), 0
    local m1 = c:process(unhex(srp_v.B), unhex(srp_v.salt), function()
      yields = yields + 1
      if coroutine.isyieldable() then
        active = active + (clock() - since)
        coroutine.yield()
        since = clock()
      end
    end)
    active = active + (clock() - since)
    results[#results + 1] = string.format("| SRP process (S, K, M1), compute only, %d slices | %.2f |",
      yields, active * 1000)
    check("SRP M1 matches srptools", m1 == unhex(srp_v.M1))
    check("SRP M2 verifies", c:verify_server(unhex(srp_v.M2)))
  end,
  function()
    local msg = opack.decode(unhex(opack_v.packed))
    timed("OPACK encode + decode _hidC", 100, function() return opack.decode(opack.encode(msg)) end)
    check("OPACK _hidC", msg._i == "_hidC" and opack.encode(msg) == unhex(opack_v.packed_norefs))
  end,
}

local function finish()
  print("")
  print("| Operation | ms per call |")
  print("| --- | ---: |")
  for _, r in ipairs(results) do print(r) end
  print(string.format("\n%s: %d check(s) failed", failures == 0 and "DONE" or "PROBLEMS", failures))
end

local runner = coroutine.create(function()
  for _, step in ipairs(steps) do
    step()
    if coroutine.isyieldable() then coroutine.yield() end
  end
end)

local function resume()
  local ok, err = coroutine.resume(runner)
  if not ok then
    failures = failures + 1
    print("ERROR " .. tostring(err))
    return finish()
  end
  if coroutine.status(runner) == "dead" then return finish() end
  if Timer and Timer.CallAfter then
    Timer.CallAfter(resume, 0.01)
  else
    return resume()
  end
end

print("Apple TV plugin core check: starting (pairing math takes a while)")
resume()
