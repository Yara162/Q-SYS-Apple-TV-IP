-- Times each primitive with os.clock and prints a markdown table.
-- Run: lua5.3 tests/bench.lua
package.path = "src/?.lua;tests/?.lua;" .. package.path

local t = require("lib.t")
local sha512 = require("crypto.sha512")
local hkdf = require("crypto.hkdf")
local aead = require("crypto.aead")
local x25519 = require("crypto.x25519")
local ed25519 = require("crypto.ed25519")
local srp = require("crypto.srp")
local opack = require("codec.opack")

local srp_v = dofile("tests/vectors/srp.lua")[1]

local function time(n, fn)
  local start = os.clock()
  for _ = 1, n do fn() end
  return (os.clock() - start) / n * 1000
end

local key = ("k"):rep(32)
local seed = ("s"):rep(32)
local sig = ed25519.sign(seed, "message")
local pub = ed25519.public_key(seed)
local msg = opack.decode(t.unhex(dofile("tests/vectors/opack.lua")[1].packed))

local rows = {
  { "SHA-512, 1 KB", 50, function() sha512.digest(("a"):rep(1024)) end },
  { "HKDF session key", 50, function() hkdf.key("", "ClientEncrypt-main", key) end },
  { "AEAD seal, 64 B (key press frame)", 50, function() aead.seal(key, aead.counter_nonce(1), ("p"):rep(64), "\8\0\0\80") end },
  { "AEAD seal, 1 KB", 20, function() aead.seal(key, aead.counter_nonce(1), ("p"):rep(1024), "") end },
  { "X25519 shared secret", 5, function() x25519.shared(key, x25519.public_key(seed)) end },
  { "Ed25519 sign", 3, function() ed25519.sign(seed, "message") end },
  { "Ed25519 verify", 3, function() ed25519.verify(pub, "message", sig) end },
  { "SRP client setup (A = g^a)", 2, function() srp.client("Pair-Setup", srp_v.pin, t.unhex(srp_v.a)) end },
  { "SRP process (S, K, M1)", 2, function()
      local c = srp.client("Pair-Setup", srp_v.pin, t.unhex(srp_v.a))
      c:process(t.unhex(srp_v.B), t.unhex(srp_v.salt))
    end },
  { "OPACK encode + decode _hidC", 200, function() opack.decode(opack.encode(msg)) end },
}

print("| Operation | ms per call |")
print("| --- | ---: |")
for _, r in ipairs(rows) do
  print(string.format("| %s | %.2f |", r[1], time(r[2], r[3])))
end
