-- Ed25519 signatures (RFC 8032), ported from TweetNaCl's crypto_sign
-- (public domain) on top of the field arithmetic in vendor/plc/ec25519.lua.
-- Structure and names follow TweetNaCl so the two can be compared.
--
--   ed25519.public_key(seed32)            -> 32-byte public key
--   ed25519.sign(seed32, msg)             -> 64-byte signature
--   ed25519.verify(public32, msg, sig64)  -> boolean

local sha512 = require("crypto.sha512")
local f = require("vendor.plc.ec25519")._internal

local sel25519 = f.sel25519
local pack25519, unpack25519 = f.pack25519, f.unpack25519
local A, Z, M, S, inv25519 = f.A, f.Z, f.M, f.S, f.inv25519

local function gf(init)
  local o = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
  if init then for i = 1, 16 do o[i] = init[i] or 0 end end
  return o
end

local gf0 = gf()
local gf1 = gf({1})
local D = gf({0x78a3, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
              0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203})
local D2 = gf({0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
               0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406})
local X = gf({0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
              0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169})
local Y = gf({0x6658, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
              0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666})
local I = gf({0xa0b0, 0x4a0e, 0x1b27, 0xc4ee, 0xe478, 0xad2f, 0x1806, 0x2f43,
              0xd7a7, 0x3dfb, 0x0099, 0x2b4d, 0xdf0b, 0x4fc1, 0x2480, 0x2b83})
-- Group order L, little-endian bytes.
local L = {0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7, 0xa2,
           0xde, 0xf9, 0xde, 0x14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10}

local function set25519(r, a) for i = 1, 16 do r[i] = a[i] end end

local function bytes_of(s)
  local t = {}
  for i = 1, #s do t[i] = s:byte(i) end
  return t
end

local function string_of(t, n)
  local c = {}
  for i = 1, n do c[i] = string.char(t[i]) end
  return table.concat(c)
end

local function par25519(a)
  local d = {}
  pack25519(d, a)
  return d[1] & 1
end

local function neq25519(a, b)
  local c, d = {}, {}
  pack25519(c, a)
  pack25519(d, b)
  for i = 1, 32 do if c[i] ~= d[i] then return true end end
  return false
end

local function pow2523(o, i)
  local c = gf()
  set25519(c, i)
  for a = 250, 0, -1 do
    S(c, c)
    if a ~= 1 then M(c, c, i) end
  end
  set25519(o, c)
end

-- Point addition in extended coordinates; p = p + q.
local function add(p, q)
  local a, b, c, d, t, e, ff, g, h = gf(), gf(), gf(), gf(), gf(), gf(), gf(), gf(), gf()
  Z(a, p[2], p[1]); Z(t, q[2], q[1]); M(a, a, t)
  A(b, p[1], p[2]); A(t, q[1], q[2]); M(b, b, t)
  M(c, p[4], q[4]); M(c, c, D2)
  M(d, p[3], q[3]); A(d, d, d)
  Z(e, b, a); Z(ff, d, c); A(g, d, c); A(h, b, a)
  M(p[1], e, ff); M(p[2], h, g); M(p[3], g, ff); M(p[4], e, h)
end

local function cswap(p, q, b)
  for i = 1, 4 do sel25519(p[i], q[i], b) end
end

local function pack(r, p)
  local tx, ty, zi = gf(), gf(), gf()
  inv25519(zi, p[3])
  M(tx, p[1], zi)
  M(ty, p[2], zi)
  pack25519(r, ty)
  r[32] = r[32] ~ (par25519(tx) << 7)
end

-- p = s * q, where s is a 32-byte little-endian scalar (byte table).
local function scalarmult(p, q, s)
  set25519(p[1], gf0); set25519(p[2], gf1); set25519(p[3], gf1); set25519(p[4], gf0)
  for i = 255, 0, -1 do
    local b = (s[(i >> 3) + 1] >> (i & 7)) & 1
    cswap(p, q, b)
    add(q, p)
    add(p, p)
    cswap(p, q, b)
  end
end

local function scalarbase(p, s)
  local q = {gf(), gf(), gf(), gf()}
  set25519(q[1], X); set25519(q[2], Y); set25519(q[3], gf1); M(q[4], X, Y)
  scalarmult(p, q, s)
end

local function point() return {gf(), gf(), gf(), gf()} end

-- r[1..32] = x mod L, where x[1..64] holds signed 64-bit limbs of base 256.
-- Uses floor division where TweetNaCl relies on arithmetic right shifts.
local function modL(r, x)
  for i = 64, 33, -1 do
    local carry = 0
    local j = i - 32
    while j < i - 12 do
      x[j] = x[j] + carry - 16 * x[i] * L[j - (i - 32) + 1]
      carry = (x[j] + 128) // 256
      x[j] = x[j] - carry * 256
      j = j + 1
    end
    x[j] = x[j] + carry
    x[i] = 0
  end
  local carry = 0
  for j = 1, 32 do
    x[j] = x[j] + carry - (x[32] // 16) * L[j]
    carry = x[j] // 256
    x[j] = x[j] & 255
  end
  for j = 1, 32 do x[j] = x[j] - carry * L[j] end
  for i = 1, 32 do
    x[i + 1] = (x[i + 1] or 0) + x[i] // 256
    r[i] = x[i] & 255
  end
end

-- Reduce a 64-byte little-endian hash modulo L.
local function reduce(hash)
  local x, r = {}, {}
  for i = 1, 64 do x[i] = hash:byte(i) end
  modL(r, x)
  return r
end

local function expand(seed)
  assert(#seed == 32, "ed25519: seed must be 32 bytes")
  local d = bytes_of(sha512.digest(seed))
  d[1] = d[1] & 248
  d[32] = (d[32] & 127) | 64
  return d
end

local ed25519 = {}

function ed25519.public_key(seed)
  local d = expand(seed)
  local p, pk = point(), {}
  scalarbase(p, d)
  pack(pk, p)
  return string_of(pk, 32)
end

function ed25519.sign(seed, msg)
  local d = expand(seed)
  local pk = ed25519.public_key(seed)
  local prefix = string_of({table.unpack(d, 33, 64)}, 32)
  local r = reduce(sha512.digest(prefix .. msg))
  local p, R = point(), {}
  scalarbase(p, r)
  pack(R, p)
  local Rs = string_of(R, 32)
  local h = reduce(sha512.digest(Rs .. pk .. msg))
  local x = {}
  for i = 1, 64 do x[i] = 0 end
  for i = 1, 32 do x[i] = r[i] end
  for i = 1, 32 do
    for j = 1, 32 do x[i + j - 1] = x[i + j - 1] + h[i] * d[j] end
  end
  local s = {}
  modL(s, x)
  return Rs .. string_of(s, 32)
end

-- Decode a public key into -A (TweetNaCl unpackneg). Returns nil if invalid.
local function unpackneg(pk)
  local r = point()
  local t, chk, num, den, den2, den4, den6 = gf(), gf(), gf(), gf(), gf(), gf(), gf()
  set25519(r[3], gf1)
  unpack25519(r[2], pk)
  S(num, r[2])
  M(den, num, D)
  Z(num, num, r[3])
  A(den, r[3], den)
  S(den2, den)
  S(den4, den2)
  M(den6, den4, den2)
  M(t, den6, num)
  M(t, t, den)
  pow2523(t, t)
  M(t, t, num)
  M(t, t, den)
  M(t, t, den)
  M(r[1], t, den)
  S(chk, r[1]); M(chk, chk, den)
  if neq25519(chk, num) then M(r[1], r[1], I) end
  S(chk, r[1]); M(chk, chk, den)
  if neq25519(chk, num) then return nil end
  if par25519(r[1]) == (pk[32] >> 7) then Z(r[1], gf0, r[1]) end
  M(r[4], r[1], r[2])
  return r
end

-- True if the 32-byte little-endian scalar is < L.
local function scalar_is_canonical(s)
  for i = 32, 1, -1 do
    local b = s:byte(i)
    if b < L[i] then return true end
    if b > L[i] then return false end
  end
  return false -- equal to L
end

function ed25519.verify(public, msg, sig)
  if type(sig) ~= "string" or #sig ~= 64 or type(public) ~= "string" or #public ~= 32 then
    return false
  end
  local Rs, Ss = sig:sub(1, 32), sig:sub(33, 64)
  if not scalar_is_canonical(Ss) then return false end
  local q = unpackneg(bytes_of(public))
  if not q then return false end
  local h = reduce(sha512.digest(Rs .. public .. msg))
  local p = point()
  scalarmult(p, q, h)
  local sb = point()
  scalarbase(sb, bytes_of(Ss))
  add(p, sb)
  local out = {}
  pack(out, p)
  return string_of(out, 32) == Rs
end

return ed25519
