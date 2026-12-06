local t = require("lib.t")
local x25519 = require("crypto.x25519")
local H = t.unhex

-- RFC 7748 section 5.2
t.test("RFC 7748 5.2 vector 1", function()
  t.eq(x25519.shared(
    H"a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
    H"e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"),
    H"c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552")
end)

t.test("RFC 7748 5.2 vector 2", function()
  t.eq(x25519.shared(
    H"4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
    H"e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493"),
    H"95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957")
end)

local function iterate(n)
  local k = "\9" .. ("\0"):rep(31)
  local u = k
  for _ = 1, n do k, u = x25519.shared(k, u), k end
  return k
end

t.test("RFC 7748 5.2 iteration x1", function()
  t.eq(iterate(1), H"422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079")
end)

t.slow_test("RFC 7748 5.2 iteration x1000", function()
  t.eq(iterate(1000), H"684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")
end)

-- RFC 7748 section 6.1
local alice_priv = H"77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"
local alice_pub = H"8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
local bob_priv = H"5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb"
local bob_pub = H"de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
local shared = H"4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"

t.test("RFC 7748 6.1 public keys", function()
  t.eq(x25519.public_key(alice_priv), alice_pub)
  t.eq(x25519.public_key(bob_priv), bob_pub)
end)

t.test("RFC 7748 6.1 shared secret, both sides", function()
  t.eq(x25519.shared(alice_priv, bob_pub), shared)
  t.eq(x25519.shared(bob_priv, alice_pub), shared)
end)

t.test("shared secret fits the Core's execution cap", function()
  local result, slices, largest = t.capped(x25519.shared_task(alice_priv, bob_pub))
  t.eq(result, shared)
  t.ok(largest < 150000, "largest slice " .. largest)
  print("      x25519.shared: " .. slices .. " slices, largest " .. largest .. " instructions")
end)
