local t = require("lib.t")
local ed25519 = require("crypto.ed25519")
local vectors = dofile("tests/vectors/ed25519.lua")
local H = t.unhex

-- RFC 8032 section 7.1, tests 1-3
local rfc = {
  { seed = H"9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
    public = H"d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    msg = "",
    sig = H"e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b" },
  { seed = H"4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
    public = H"3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
    msg = H"72",
    sig = H"92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00" },
  { seed = H"c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
    public = H"fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
    msg = H"af82",
    sig = H"6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a" },
}

for i, v in ipairs(rfc) do
  t.test("RFC 8032 test " .. i .. " public key", function()
    t.eq(ed25519.public_key(v.seed), v.public)
  end)
  t.test("RFC 8032 test " .. i .. " sign", function()
    t.eq(ed25519.sign(v.seed, v.msg), v.sig)
  end)
  t.test("RFC 8032 test " .. i .. " verify", function()
    t.eq(ed25519.verify(v.public, v.msg, v.sig), true)
  end)
end

for i, v in ipairs(vectors) do
  t.test("cryptography vector " .. i .. " (" .. #H(v.msg) .. "-byte message)", function()
    t.eq(ed25519.public_key(H(v.seed)), H(v.public))
    t.eq(ed25519.sign(H(v.seed), H(v.msg)), H(v.sig))
    t.eq(ed25519.verify(H(v.public), H(v.msg), H(v.sig)), true)
  end)
end

local function flip(s, i)
  return s:sub(1, i - 1) .. string.char(s:byte(i) ~ 1) .. s:sub(i + 1)
end

local v = rfc[2]

t.test("verify rejects flipped message bit", function()
  t.eq(ed25519.verify(v.public, flip(v.msg, 1), v.sig), false)
end)

t.test("verify rejects flipped bit in R", function()
  t.eq(ed25519.verify(v.public, v.msg, flip(v.sig, 1)), false)
end)

t.test("verify rejects flipped bit in S", function()
  t.eq(ed25519.verify(v.public, v.msg, flip(v.sig, 40)), false)
end)

t.test("verify rejects the wrong public key", function()
  t.eq(ed25519.verify(rfc[1].public, v.msg, v.sig), false)
end)

t.test("verify rejects a 63-byte signature", function()
  t.eq(ed25519.verify(v.public, v.msg, v.sig:sub(1, 63)), false)
end)

t.test("verify rejects non-canonical S (S + L)", function()
  -- Add L to S as little-endian 256-bit integers.
  local L = H"edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010"
  local s, out, carry = v.sig:sub(33), {}, 0
  for i = 1, 32 do
    local sum = s:byte(i) + L:byte(i) + carry
    out[i] = string.char(sum & 0xff)
    carry = sum >> 8
  end
  t.eq(ed25519.verify(v.public, v.msg, v.sig:sub(1, 32) .. table.concat(out)), false)
end)

t.test("sign and verify fit the Core's execution cap", function()
  local sig, s1, l1 = t.capped(ed25519.sign_task(rfc[3].seed, rfc[3].msg))
  t.eq(sig, rfc[3].sig)
  local ok, s2, l2 = t.capped(ed25519.verify_task(rfc[3].public, rfc[3].msg, rfc[3].sig))
  t.eq(ok, true)
  t.ok(l1 < 150000 and l2 < 150000, "largest slices " .. l1 .. ", " .. l2)
  print("      ed25519 sign: " .. s1 .. " callbacks (largest " .. l1 .. "), verify: " .. s2 .. " (largest " .. l2 .. ")")
end)
