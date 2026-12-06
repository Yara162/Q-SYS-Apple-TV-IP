-- Ed25519 signatures (RFC 8032), ported from TweetNaCl's crypto_sign
-- (public domain) on top of crypto/fe25519 (ref10-style field arithmetic).
-- Structure and names follow TweetNaCl so the two can be compared.
--
--   ed25519.public_key(seed32)            -> 32-byte public key
--   ed25519.sign(seed32, msg)             -> 64-byte signature
--   ed25519.verify(public32, msg, sig64)  -> boolean
--   ed25519.public_key_task, ed25519.sign_task, ed25519.verify_task
--       the same as resumable tasks (see task.lua) for the Q-SYS Core

local sha512 = require("crypto.sha512")
local fe = require("crypto.fe25519")
local task = require("task")

local function unhex(h)
  return (h:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
end
local function const(h) return fe.frombytes(fe.new(), unhex(h)) end

local gf = fe.new
local gf0 = fe.new(0)
local gf1 = fe.new(1)
local D = const("a3785913ca4deb75abd841414d0a700098e879777940c78c73fe6f2bee6c0352")
local D2 = const("59f1b226949bd6eb56b183829a14e00030d1f3eef2808e19e7fcdf56dcd90624")
local X = const("1ad5258f602d56c9b2a7259560c72c695cdcd6fd31e2a4c0fe536ecdd3366921")
local Y = const("5866666666666666666666666666666666666666666666666666666666666666")
local I = const("b0a00e4a271beec478e42fad0618432fa7d7fb3d99004d2b0bdfc14f8024832b")
local A, Z, M, S = fe.add, fe.sub, fe.mul, fe.sq

-- Instructions per point addition: 9 multiplies, 8 adds/subs, temporaries.
local ADD_COST = 9 * fe.MUL_COST + 8 * fe.ADD_COST + 200
-- Per scalar-multiplication bit: two additions and two 4-coordinate swaps.
local BIT_COST = 2 * ADD_COST + 8 * fe.CSWAP_COST + 100
-- Encoding a point: one inversion, two multiplies, one tobytes.
local PACK_COST = fe.INVERT_COST + 2 * fe.MUL_COST + 2 * fe.TOBYTES_COST + 500
-- reduce() of a 64-byte hash, and the sign step's 32x32 product plus modL.
local REDUCE_COST = 25000
local SIGN_S_COST = 45000
-- Group order L, little-endian bytes.
local L = {0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7, 0xa2,
           0xde, 0xf9, 0xde, 0x14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10}

local function set25519(r, a) fe.copy(r, a) end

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

local par25519 = fe.isnegative
local function neq25519(a, b) return not fe.equal(a, b) end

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
  for i = 1, 4 do fe.cswap(p[i], q[i], b) end
end

-- Encode a point: y with the sign of x in the top bit. Returns 32 bytes.
local function pack(p)
  local tx, ty, zi = gf(), gf(), gf()
  fe.invert(zi, p[3])
  M(tx, p[1], zi)
  M(ty, p[2], zi)
  local r = fe.tobytes(ty)
  return r:sub(1, 31) .. string.char(r:byte(32) ~ (par25519(tx) << 7))
end

-- Task: p = s * q, where s is a 32-byte little-endian scalar (byte table).
-- One task unit per bit.
local function scalarmult_task(p, q, s)
  set25519(p[1], gf0); set25519(p[2], gf1); set25519(p[3], gf1); set25519(p[4], gf0)
  return task.loop(256, function(n)
    local i = 256 - n -- bits 255 down to 0
    local b = (s[(i >> 3) + 1] >> (i & 7)) & 1
    cswap(p, q, b)
    add(q, p)
    add(p, p)
    cswap(p, q, b)
  end, BIT_COST)
end

local function scalarbase_task(p, s)
  local q = {gf(), gf(), gf(), gf()}
  set25519(q[1], X); set25519(q[2], Y); set25519(q[3], gf1); M(q[4], X, Y)
  return scalarmult_task(p, q, s)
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

local HASH = function(n) return sha512.cost(n) end

function ed25519.public_key_task(seed)
  local d, p = nil, point()
  return task.seq({
    { function() d = expand(seed) end, HASH(32) + 500 },
    function() return scalarbase_task(p, d) end,
    { function() return pack(p) end, PACK_COST },
  })
end

function ed25519.sign_task(seed, msg)
  local d, pk, r, Rs
  local p = point()
  return task.seq({
    { function() d = expand(seed) end, HASH(32) + 500 },
    function() return ed25519.public_key_task(seed) end,
    { function(public)
        pk = public
        local prefix = string_of({table.unpack(d, 33, 64)}, 32)
        r = reduce(sha512.digest(prefix .. msg))
      end, HASH(32 + #msg) + REDUCE_COST },
    function() return scalarbase_task(p, r) end,
    { function() Rs = pack(p) end, PACK_COST },
    { function()
        local h = reduce(sha512.digest(Rs .. pk .. msg))
        local x = {}
        for i = 1, 64 do x[i] = 0 end
        for i = 1, 32 do x[i] = r[i] end
        for i = 1, 32 do
          for j = 1, 32 do x[i + j - 1] = x[i + j - 1] + h[i] * d[j] end
        end
        local sc = {}
        modL(sc, x)
        return Rs .. string_of(sc, 32)
      end, HASH(64 + #msg) + REDUCE_COST + SIGN_S_COST },
  })
end

-- Decode a public key into -A (TweetNaCl unpackneg). Returns nil if invalid.
local function unpackneg(pk)
  local r = point()
  local t, chk, num, den, den2, den4, den6 = gf(), gf(), gf(), gf(), gf(), gf(), gf()
  set25519(r[3], gf1)
  fe.frombytes(r[2], pk)
  S(num, r[2])
  M(den, num, D)
  Z(num, num, r[3])
  A(den, r[3], den)
  S(den2, den)
  S(den4, den2)
  M(den6, den4, den2)
  M(t, den6, num)
  M(t, t, den)
  fe.pow22523(t, t)
  M(t, t, num)
  M(t, t, den)
  M(t, t, den)
  M(r[1], t, den)
  S(chk, r[1]); M(chk, chk, den)
  if neq25519(chk, num) then M(r[1], r[1], I) end
  S(chk, r[1]); M(chk, chk, den)
  if neq25519(chk, num) then return nil end
  if par25519(r[1]) == (pk:byte(32) >> 7) then Z(r[1], gf0, r[1]) end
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

function ed25519.verify_task(public, msg, sig)
  if type(sig) ~= "string" or #sig ~= 64 or type(public) ~= "string" or #public ~= 32 then
    return task.value(false)
  end
  local Rs, Ss = sig:sub(1, 32), sig:sub(33, 64)
  if not scalar_is_canonical(Ss) then return task.value(false) end
  local q, h
  local p, sb = point(), point()
  local invalid = false
  return task.seq({
    { function()
        q = unpackneg(public)
        if not q then invalid = true; return end
        h = reduce(sha512.digest(Rs .. public .. msg))
      end, fe.POW22523_COST + 20 * fe.MUL_COST + 6 * fe.TOBYTES_COST + HASH(64 + #msg) + REDUCE_COST },
    function()
      if invalid then return end
      return scalarmult_task(p, q, h)
    end,
    function()
      if invalid then return end
      return scalarbase_task(sb, bytes_of(Ss))
    end,
    { function()
        if invalid then return false end
        add(p, sb)
        return pack(p) == Rs
      end, ADD_COST + PACK_COST },
  })
end

function ed25519.public_key(seed) return task.sync(ed25519.public_key_task(seed)) end
function ed25519.sign(seed, msg) return task.sync(ed25519.sign_task(seed, msg)) end
function ed25519.verify(public, msg, sig) return task.sync(ed25519.verify_task(public, msg, sig)) end

return ed25519
