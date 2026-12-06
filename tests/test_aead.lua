local t = require("lib.t")
local aead = require("crypto.aead")
local vectors = dofile("tests/vectors/aead.lua")
local H = t.unhex

-- RFC 8439 section 2.8.2
local rfc = {
  key = H"808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
  nonce = H"070000004041424344454647",
  aad = H"50515253c0c1c2c3c4c5c6c7",
  plain = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.",
  sealed = H[[d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6
    3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36
    92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc
    3ff4def08e4b7a9de576d26586cec64b6116
    1ae10b594f09e26a7e902ecbd0600691]],
}

t.test("RFC 8439 2.8.2 seal", function()
  t.eq(aead.seal(rfc.key, rfc.nonce, rfc.plain, rfc.aad), rfc.sealed)
end)

t.test("RFC 8439 2.8.2 open", function()
  t.eq(aead.open(rfc.key, rfc.nonce, rfc.sealed, rfc.aad), rfc.plain)
end)

t.test("counter_nonce layout (counter first, little-endian)", function()
  t.eq(aead.counter_nonce(0), ("\0"):rep(12))
  t.eq(aead.counter_nonce(1), "\1" .. ("\0"):rep(11))
  t.eq(aead.counter_nonce(0x0102), "\2\1" .. ("\0"):rep(10))
end)

t.test("label_nonce layout (4 zero bytes, then label)", function()
  t.eq(aead.label_nonce("PV-Msg02"), "\0\0\0\0PV-Msg02")
end)

for _, v in ipairs(vectors) do
  local nonce = v.kind == "counter" and aead.counter_nonce(v.counter) or aead.label_nonce(H(v.label))
  local name = v.kind == "counter" and ("pyatv session frame, counter " .. v.counter) or "pyatv PS-Msg05"
  t.test(name .. " seal", function()
    t.eq(aead.seal(H(v.key), nonce, H(v.plain), H(v.aad)), H(v.sealed))
  end)
  t.test(name .. " open", function()
    t.eq(aead.open(H(v.key), nonce, H(v.sealed), H(v.aad)), H(v.plain))
  end)
end

local function flip(s, i)
  return s:sub(1, i - 1) .. string.char(s:byte(i) ~ 1) .. s:sub(i + 1)
end

t.test("open rejects flipped ciphertext bit", function()
  t.eq(aead.open(rfc.key, rfc.nonce, flip(rfc.sealed, 1), rfc.aad), nil)
end)

t.test("open rejects flipped tag bit", function()
  t.eq(aead.open(rfc.key, rfc.nonce, flip(rfc.sealed, #rfc.sealed), rfc.aad), nil)
end)

t.test("open rejects changed AAD", function()
  t.eq(aead.open(rfc.key, rfc.nonce, rfc.sealed, flip(rfc.aad, 1)), nil)
end)

t.test("open rejects wrong nonce", function()
  t.eq(aead.open(rfc.key, aead.counter_nonce(5), rfc.sealed, rfc.aad), nil)
end)

t.test("open rejects input shorter than the tag", function()
  t.eq(aead.open(rfc.key, rfc.nonce, ("\0"):rep(15), rfc.aad), nil)
end)

t.test("nil AAD equals empty AAD; empty plaintext round-trips", function()
  local sealed = aead.seal(rfc.key, rfc.nonce, "", nil)
  t.eq(#sealed, 16)
  t.eq(aead.open(rfc.key, rfc.nonce, sealed, ""), "")
end)

t.test("multi-chunk messages round-trip and match a single pass", function()
  local key = ("k"):rep(32)
  for _, n in ipairs({ 1023, 1024, 1025, 3506, 5000 }) do
    local plain = ("abcdefg"):rep(1000):sub(1, n)
    local sealed = aead.seal(key, aead.counter_nonce(7), plain, "\8\0\0\0")
    local plc = require("vendor.plc.aead_chacha_poly")
    local ct, tag = plc.encrypt("\8\0\0\0", key, aead.counter_nonce(7):sub(5), aead.counter_nonce(7):sub(1, 4), plain)
    t.eq(sealed, ct .. tag, "size " .. n)
    t.eq(aead.open(key, aead.counter_nonce(7), sealed, "\8\0\0\0"), plain, "open size " .. n)
  end
end)

t.test("a 3.5 KB frame fits the Core's execution cap", function()
  local key, plain = ("k"):rep(32), ("x"):rep(3506)
  local sealed, s1, l1 = t.capped(aead.seal_task(key, aead.counter_nonce(3), plain, "\8\0\13\194"))
  local opened, s2, l2 = t.capped(aead.open_task(key, aead.counter_nonce(3), sealed, "\8\0\13\194"))
  t.eq(opened, plain)
  t.ok(l1 < 150000 and l2 < 150000, "largest slices " .. l1 .. ", " .. l2)
end)
