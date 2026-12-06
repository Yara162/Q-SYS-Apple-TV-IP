-- Unsigned big integers sized for SRP-6a over the RFC 5054 3072-bit group.
--
-- Numbers are little-endian arrays of 30-bit limbs, kept normalized (no
-- high zero limbs; zero is {0}). A limb product is under 2^60, so the
-- Montgomery inner step t + a*b + m*n + carry stays under 2^62, inside Lua's
-- signed 64-bit integers.
--
-- The Montgomery operations also come as resumable tasks (see task.lua) that
-- do one row of a multiplication per unit, so SRP fits the Q-SYS Core's
-- per-callback instruction cap.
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
--   ctx:modpow(base, exp)           -> base^exp mod N   (base < N)
--   bigint.mont_task(N_bytes), ctx:modmul_task(a, b), ctx:modpow_task(base, exp)
--       the same as tasks; .result holds the value when done

local task = require("task")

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

-- Lua VM instructions per Montgomery row, per limb (measured), for tasks.
local ROW_COST_PER_LIMB = 16

-- One row of a Montgomery product (CIOS with the multiply and reduce loops
-- fused): t = (t + a[i] * b + m * N) / 2^30. t has k + 1 limbs.
local function mont_row(t, ai, b, N, k, n0)
  local s = t[1] + ai * b[1]
  local m = ((s & MASK) * n0) & MASK
  local C = (s + m * N[1]) >> BITS
  for j = 2, k do
    s = t[j] + ai * b[j] + m * N[j] + C
    t[j - 1] = s & MASK
    C = s >> BITS
  end
  s = t[k + 1] + C
  t[k] = s & MASK
  t[k + 1] = s >> BITS
end

local function mont_finish(t, N, k)
  if geq(t, N, k) then sub_in_place(t, N, k) end
  t[k + 1] = nil
  return t
end

-- Montgomery product a*b*R^-1 mod N, with R = 2^(30k). a, b are k-limb
-- arrays < N. Returns a new k-limb array < N.
function Mont:mul(a, b)
  local N, k, n0 = self.N, self.k, self.n0
  local t = {}
  for i = 1, k + 1 do t[i] = 0 end
  for i = 1, k do mont_row(t, a[i], b, N, k, n0) end
  return mont_finish(t, N, k)
end

-- The same as a task: one row per unit.
function Mont:mul_task(a, b)
  local N, k, n0 = self.N, self.k, self.n0
  local t = {}
  for i = 1, k + 1 do t[i] = 0 end
  local i = 1
  local row_cost = self.row_cost
  local tk
  tk = task.new(function(_, budget)
    local used = 0
    while i <= k do
      if used > 0 and used + row_cost > budget then return used, false end
      mont_row(t, a[i], b, N, k, n0)
      used = used + row_cost
      i = i + 1
    end
    tk.result = mont_finish(t, N, k)
    return used + 20 * k, true
  end)
  return tk
end

-- Context setup: n0 = -N^-1 mod 2^30, and R^2 mod N by 2 * 30k doublings of
-- 1 with conditional subtraction (no general division needed).
function M.mont_task(N_bytes)
  local N = M.from_bytes(N_bytes)
  if N[1] & 1 == 0 then error("bigint: modulus must be odd") end
  local k = #N
  local ctx = setmetatable({N = N, k = k, row_cost = ROW_COST_PER_LIMB * k}, Mont)

  -- Newton iteration: each step doubles the number of correct low bits.
  local inv = 1
  for _ = 1, 5 do inv = (inv * (2 - N[1] * inv)) & MASK end
  ctx.n0 = (-inv) & MASK

  local r = fixed({1}, k)
  local function double()
    local carry = 0
    for i = 1, k do
      local s = (r[i] << 1) | carry
      r[i] = s & MASK
      carry = s >> BITS
    end
    r[k + 1] = carry
    if geq(r, N, k) then sub_in_place(r, N, k) end
    r[k + 1] = nil
  end
  return task.seq({
    function() return task.loop(2 * BITS * k, double, 16 * k) end,
    function()
      ctx.R2 = r
      ctx.one = fixed({1}, k)
      return ctx
    end,
  })
end

function M.mont(N_bytes) return task.sync(M.mont_task(N_bytes)) end

-- Runs a list of operations on named slots: {"mul", dst, a, b} is a
-- Montgomery product (as a row-by-row task), {"copy", dst, src} a copy.
local function ops_task(ctx, slots, ops)
  local i, current = 1, nil
  return task.new(function(_, budget)
    local used = 0
    while i <= #ops do
      local op = ops[i]
      if op[1] == "copy" then
        slots[op[2]] = slots[op[3]]
        used = used + 10
        i = i + 1
      else
        current = current or ctx:mul_task(slots[op[3]], slots[op[4]])
        local u, done = current:run(budget - used)
        used = used + u
        if not done then return used, false end
        slots[op[2]] = current.result
        current = nil
        i = i + 1
      end
      if used >= budget and i <= #ops then return used, false end
    end
    return used, true
  end)
end

-- a*b mod N = Mont(Mont(a, b), R^2).
function Mont:modmul_task(a, b)
  local slots = { a = fixed(a, self.k), b = fixed(b, self.k), R2 = self.R2 }
  return task.seq({
    function() return ops_task(self, slots, { { "mul", "ab", "a", "b" }, { "mul", "r", "ab", "R2" } }) end,
    function() return normalize(slots.r) end,
  })
end

function Mont:modmul(a, b) return task.sync(self:modmul_task(a, b)) end

-- Fixed 4-bit window exponentiation: about bits + bits/4 + 15 Montgomery
-- products instead of about 1.5 * bits for plain square-and-multiply.
function Mont:modpow_task(base, exp)
  local k = self.k
  local slots = { base = fixed(base, k), R2 = self.R2, one = self.one }
  local ops = {
    { "mul", 0, "one", "R2" },  -- 1 in Montgomery form
    { "mul", 1, "base", "R2" }, -- base in Montgomery form
  }
  for w = 2, 15 do ops[#ops + 1] = { "mul", w, w - 1, 1 } end

  -- 4-bit windows of the exponent from the top; window w covers bits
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
  local started = false
  for w = (#exp * BITS + 3) // 4 - 1, 0, -1 do
    local v = window(w)
    if started then
      for _ = 1, 4 do ops[#ops + 1] = { "mul", "x", "x", "x" } end
      if v ~= 0 then ops[#ops + 1] = { "mul", "x", "x", v } end
    elseif v ~= 0 then
      ops[#ops + 1] = { "copy", "x", v }
      started = true
    end
  end
  if not started then ops[#ops + 1] = { "copy", "x", 0 } end
  ops[#ops + 1] = { "mul", "result", "x", "one" } -- leave Montgomery form

  return task.seq({
    function() return ops_task(self, slots, ops) end,
    function() return normalize(slots.result) end,
  })
end

function Mont:modpow(base, exp) return task.sync(self:modpow_task(base, exp)) end

return M
