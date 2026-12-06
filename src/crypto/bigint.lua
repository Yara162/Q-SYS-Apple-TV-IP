-- Unsigned big integers sized for SRP-6a over the RFC 5054 3072-bit group.
--
-- Numbers are little-endian arrays of 30-bit limbs, kept normalized (no
-- high zero limbs; zero is {0}). A limb product is under 2^60, so the
-- Montgomery inner step t + a*b + m*n + carry stays under 2^62, inside Lua's
-- signed 64-bit integers.
--
-- Montgomery multiplication ticks the scheduler once per row, so SRP runs in
-- slices inside a coroutine on the Q-SYS Core (see sched.lua).
--
-- Only what SRP needs is here: byte conversion, add, sub, compare, plain
-- multiply, and Montgomery modular multiply/exponentiate. There is no
-- general division; modular inputs must already be below the modulus.
--
--   bigint.from_bytes(be)          bigint.to_bytes(n)  (minimal, "\0" for 0)
--   bigint.to_bytes_padded(n, len) bigint.cmp(a, b) -> -1 | 0 | 1
--   bigint.add(a, b)  bigint.sub(a, b) (a >= b)  bigint.mul(a, b)
--   local ctx = bigint.mont(N_bytes)          (N odd)
--   ctx:modmul(a, b)                -> a*b mod N        (a, b < N)
--   ctx:modpow(base, exp, step)     -> base^exp mod N   (base < N)
--     step, if given, is called every 32 modular multiplications so a
--     caller can yield (e.g. from a coroutine on the Q-SYS Core).

local sched = require("sched")

local M = {}

local BITS = 30
local MASK = (1 << BITS) - 1

local function normalize(n)
  local i = #n
  while i > 1 and n[i] == 0 do n[i] = nil; i = i - 1 end
  if i == 0 then n[1] = 0 end
  return n
end

function M.from_bytes(s)
  local n, acc, nbits, k = {}, 0, 0, 1
  for i = #s, 1, -1 do
    acc = acc | (s:byte(i) << nbits)
    nbits = nbits + 8
    if nbits >= BITS then
      n[k] = acc & MASK; k = k + 1
      acc = acc >> BITS
      nbits = nbits - BITS
    end
  end
  if nbits > 0 then n[k] = acc end
  return normalize(n)
end

function M.to_bytes_padded(n, len)
  local out, acc, nbits = {}, 0, 0
  for i = 1, #n do
    acc = acc | (n[i] << nbits)
    nbits = nbits + BITS
    while nbits >= 8 do
      out[#out + 1] = acc & 0xff
      acc = acc >> 8
      nbits = nbits - 8
    end
  end
  while nbits > 0 do
    out[#out + 1] = acc & 0xff
    acc = acc >> 8
    nbits = nbits - 8
  end
  local k = #out
  while k > 1 and out[k] == 0 do out[k] = nil; k = k - 1 end
  local chars = {}
  for i = k, 1, -1 do chars[#chars + 1] = string.char(out[i]) end
  local s = table.concat(chars)
  if len then
    if #s > len then error("bigint: value does not fit in " .. len .. " bytes") end
    s = ("\0"):rep(len - #s) .. s
  end
  return s
end

function M.to_bytes(n) return M.to_bytes_padded(n, nil) end

function M.cmp(a, b)
  a, b = normalize({table.unpack(a)}), normalize({table.unpack(b)})
  if #a ~= #b then return #a < #b and -1 or 1 end
  for i = #a, 1, -1 do
    if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end
  end
  return 0
end

function M.add(a, b)
  local r, carry = {}, 0
  for i = 1, math.max(#a, #b) do
    local s = (a[i] or 0) + (b[i] or 0) + carry
    r[i] = s & MASK
    carry = s >> BITS
  end
  if carry > 0 then r[#r + 1] = carry end
  return normalize(r)
end

function M.sub(a, b)
  local r, borrow = {}, 0
  for i = 1, #a do
    local s = a[i] - (b[i] or 0) - borrow
    if s < 0 then s = s + (1 << BITS); borrow = 1 else borrow = 0 end
    r[i] = s
  end
  for i = #a + 1, #b do
    if b[i] ~= 0 then borrow = 1 end
  end
  if borrow ~= 0 then error("bigint: sub would go negative") end
  return normalize(r)
end

function M.mul(a, b)
  local r = {}
  for i = 1, #a + #b do r[i] = 0 end
  for i = 1, #a do
    local ai, carry = a[i], 0
    for j = 1, #b do
      local s = r[i + j - 1] + ai * b[j] + carry
      r[i + j - 1] = s & MASK
      carry = s >> BITS
    end
    r[i + #b] = r[i + #b] + carry
  end
  return normalize(r)
end

---------------------------------------------------------------- Montgomery

local Mont = {}
Mont.__index = Mont

-- Pad n to exactly k limbs (n must have at most k significant limbs).
local function fixed(n, k)
  local r = {}
  for i = 1, k do r[i] = n[i] or 0 end
  for i = k + 1, #n do
    if n[i] ~= 0 then error("bigint: operand larger than modulus width") end
  end
  return r
end

-- r >= N ? (both k-limb arrays, r may carry an extra high limb at k+1)
local function geq(r, N, k)
  if (r[k + 1] or 0) ~= 0 then return true end
  for i = k, 1, -1 do
    if r[i] ~= N[i] then return r[i] > N[i] end
  end
  return true
end

local function sub_in_place(r, N, k)
  local borrow = 0
  for i = 1, k do
    local s = r[i] - N[i] - borrow
    if s < 0 then s = s + (1 << BITS); borrow = 1 else borrow = 0 end
    r[i] = s
  end
  r[k + 1] = (r[k + 1] or 0) - borrow
end

-- Lua VM instructions per Montgomery row, per limb (measured), for ticking.
local ROW_COST_PER_LIMB = 16

-- Montgomery product a*b*R^-1 mod N (CIOS with the multiply and reduce
-- loops fused), with R = 2^(30k). a, b are k-limb arrays < N. Returns a new
-- k-limb array < N.
function Mont:mul(a, b)
  local N, k, n0 = self.N, self.k, self.n0
  local tick, row_cost = sched.tick, self.row_cost
  local t = {}
  for i = 1, k + 1 do t[i] = 0 end
  local N1, b1 = N[1], b[1]
  for i = 1, k do
    local ai = a[i]
    local s = t[1] + ai * b1
    local m = ((s & MASK) * n0) & MASK
    local C = (s + m * N1) >> BITS
    for j = 2, k do
      s = t[j] + ai * b[j] + m * N[j] + C
      t[j - 1] = s & MASK
      C = s >> BITS
    end
    s = t[k + 1] + C
    t[k] = s & MASK
    t[k + 1] = s >> BITS
    tick(row_cost)
  end
  if geq(t, N, k) then sub_in_place(t, N, k) end
  t[k + 1] = nil
  return t
end

function M.mont(N_bytes)
  local N = M.from_bytes(N_bytes)
  if N[1] & 1 == 0 then error("bigint: modulus must be odd") end
  local k = #N
  local ctx = setmetatable({N = N, k = k, row_cost = ROW_COST_PER_LIMB * k}, Mont)

  -- n0 = -N^-1 mod 2^30, by Newton iteration (each step doubles the
  -- number of correct low bits).
  local inv = 1
  for _ = 1, 5 do inv = (inv * (2 - N[1] * inv)) & MASK end
  ctx.n0 = (-inv) & MASK

  -- R^2 mod N by repeated doubling of 1 with conditional subtraction.
  local r = fixed({1}, k)
  for _ = 1, 2 * BITS * k do
    local carry = 0
    for i = 1, k do
      local s = (r[i] << 1) | carry
      r[i] = s & MASK
      carry = s >> BITS
    end
    r[k + 1] = carry
    if geq(r, N, k) then sub_in_place(r, N, k) end
    r[k + 1] = nil
    sched.tick(12 * k)
  end
  ctx.R2 = r
  ctx.one = fixed({1}, k)
  return ctx
end

function Mont:modmul(a, b)
  local k = self.k
  local ab = self:mul(fixed(a, k), fixed(b, k)) -- a*b*R^-1
  return normalize(self:mul(ab, self.R2))       -- a*b
end

-- Fixed 4-bit window exponentiation: about bits + bits/4 + 15 Montgomery
-- products instead of about 1.5 * bits for plain square-and-multiply.
function Mont:modpow(base, exp, step)
  local k = self.k
  local count = 0
  local function mul(a, b)
    count = count + 1
    if step and count % 32 == 0 then step() end
    return self:mul(a, b)
  end
  -- table[w] = base^w in Montgomery form, w = 0..15
  local tbl = {}
  tbl[0] = self:mul(self.one, self.R2)
  tbl[1] = self:mul(fixed(base, k), self.R2)
  for w = 2, 15 do tbl[w] = mul(tbl[w - 1], tbl[1]) end

  -- 4-bit windows of the exponent, from the top; window w covers bits
  -- 4w .. 4w+3 (limbs are 30 bits, so a window may span two limbs).
  local function window(w)
    local v = 0
    for b = 3, 0, -1 do
      local pos = 4 * w + b
      local limb = exp[pos // BITS + 1] or 0
      v = (v << 1) | ((limb >> (pos % BITS)) & 1)
    end
    return v
  end
  local x = nil
  for w = (#exp * BITS + 3) // 4 - 1, 0, -1 do
    local v = window(w)
    if x then
      for _ = 1, 4 do x = mul(x, x) end
      if v ~= 0 then x = mul(x, tbl[v]) end
    elseif v ~= 0 then
      x = tbl[v]
    end
  end
  x = x or tbl[0]
  return normalize(self:mul(x, self.one)) -- leave Montgomery form
end

return M
