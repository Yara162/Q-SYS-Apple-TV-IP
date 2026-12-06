-- X25519 key agreement (RFC 7748), on crypto/fe25519. Keys are 32-byte
-- strings; private keys are clamped internally.
--
--   x25519.public_key(private)            -> 32 bytes
--   x25519.shared(private, peer_public)   -> 32 bytes
--   x25519.public_key_task(private), x25519.shared_task(private, peer_public)
--       the same as resumable tasks (see task.lua) for the Q-SYS Core

local fe = require("crypto.fe25519")
local task = require("task")

local M = {}

local mul, sq, add, sub, cswap = fe.mul, fe.sq, fe.add, fe.sub, fe.cswap

-- Per ladder step: 5 multiplies, 4 squares, 9 adds/subs, 1 small multiply,
-- 2 swaps, plus bit handling.
local STEP_COST = 5 * fe.MUL_COST + 4 * fe.SQ_COST + 9 * fe.ADD_COST + 2 * fe.CSWAP_COST + 200

local BASE = "\9" .. ("\0"):rep(31)

-- RFC 7748 section 5 Montgomery ladder, one task unit per bit.
local function scalarmult_task(k, u)
  assert(#k == 32, "x25519: private key must be 32 bytes")
  assert(#u == 32, "x25519: public key must be 32 bytes")
  local kb = { k:byte(1, 32) }
  kb[1] = kb[1] & 248
  kb[32] = (kb[32] & 127) | 64

  local x1 = fe.frombytes(fe.new(), u)
  local x2, z2 = fe.new(1), fe.new(0)
  local x3, z3 = fe.copy(fe.new(), x1), fe.new(1)
  local a, aa, b, bb, e, c, d, da, cb = fe.new(), fe.new(), fe.new(), fe.new(),
    fe.new(), fe.new(), fe.new(), fe.new(), fe.new()
  local swap = 0

  local function ladder_step(i)
    local t = 255 - i -- bits 254 down to 0
    local bit = (kb[(t >> 3) + 1] >> (t & 7)) & 1
    swap = swap ~ bit
    cswap(x2, x3, swap)
    cswap(z2, z3, swap)
    swap = bit

    add(a, x2, z2); sq(aa, a)
    sub(b, x2, z2); sq(bb, b)
    sub(e, aa, bb)
    add(c, x3, z3); sub(d, x3, z3)
    mul(da, d, a); mul(cb, c, b)
    add(x3, da, cb); sq(x3, x3)
    sub(z3, da, cb); sq(z3, z3); mul(z3, z3, x1)
    mul(x2, aa, bb)
    fe.mul_small(z2, e, 121665); add(z2, z2, aa); mul(z2, z2, e)
  end

  return task.seq({
    function() return task.loop(255, ladder_step, STEP_COST) end,
    { function()
        cswap(x2, x3, swap)
        cswap(z2, z3, swap)
        fe.invert(z2, z2)
        mul(x2, x2, z2)
        return fe.tobytes(x2)
      end, fe.INVERT_COST + fe.TOBYTES_COST + 1000 },
  })
end

function M.public_key_task(private) return scalarmult_task(private, BASE) end
function M.shared_task(private, peer_public) return scalarmult_task(private, peer_public) end

function M.public_key(private) return task.sync(M.public_key_task(private)) end
function M.shared(private, peer_public) return task.sync(M.shared_task(private, peer_public)) end

return M
