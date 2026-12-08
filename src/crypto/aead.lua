-- ChaCha20-Poly1305 AEAD (RFC 8439) and the two nonce layouts Companion uses.
--
--   aead.seal(key, nonce12, plaintext, aad)  -> ciphertext .. 16-byte tag
--   aead.open(key, nonce12, sealed, aad)     -> plaintext, or nil if the tag
--                                               does not verify
--   aead.seal_task, aead.open_task           the same as resumable tasks
--                                               (open's result is false on
--                                               a bad tag)
--   aead.label_nonce("PS-Msg05")             -> "\0\0\0\0PS-Msg05"
--       pairing messages (pyatv Chacha20Cipher8byteNonce)
--   aead.hap_nonce(n)                        -> 4 zero bytes, then n as 8
--       bytes little-endian; AirPlay 2 HAP blocks (airplay/hap.lua)
--   aead.counter_nonce(n)                    -> 8-byte little-endian n, then
--       4 zero bytes; encrypted session frames (pyatv Chacha20Cipher with
--       nonce_length=12: the counter as a 12-byte little-endian integer)

local plc_aead = require("vendor.plc.aead_chacha_poly")
local chacha20 = require("vendor.plc.chacha20")
local poly1305 = require("vendor.plc.poly1305")
local task = require("task")

local M = {}

local TAG_LEN = 16

local function pad16(s) return ("\0"):rep((16 - #s % 16) % 16) end

-- Work in 512-byte chunks so large frames (an app list is ~3.5 KB) are
-- split across task units. Costs are Lua instructions, measured.
local CHUNK = 512
local CHACHA_COST = 70 * CHUNK + 300
local POLY_COST = 8 * CHUNK + 200

-- Task: ChaCha20 keystream XOR from block counter 1, chunk by chunk.
local function xor_task(key, nonce, data)
  local out = {}
  local n = (#data + CHUNK - 1) // CHUNK
  return task.seq({
    function()
      return task.loop(n, function(c)
        local pos = (c - 1) * CHUNK + 1
        out[c] = chacha20.encrypt(key, 1 + (pos - 1) // 64, nonce, data:sub(pos, pos + CHUNK - 1))
      end, CHACHA_COST)
    end,
    function() return table.concat(out) end,
  })
end

-- Task: Poly1305 tag over aad and ciphertext (RFC 8439 section 2.8).
local function tag_task(key, nonce, aad, ct)
  local mac_data = aad .. pad16(aad) .. ct .. pad16(ct)
    .. string.pack("<I8", #aad) .. string.pack("<I8", #ct)
  local st
  local n = (#mac_data + CHUNK - 1) // CHUNK
  return task.seq({
    { function() st = poly1305.init(plc_aead.poly_keygen(key, nonce)) end, 3000 },
    function()
      -- update() needs 16-byte multiples except for the last piece.
      return task.loop(n, function(c)
        local pos = (c - 1) * CHUNK + 1
        poly1305.update(st, mac_data:sub(pos, pos + CHUNK - 1))
      end, POLY_COST)
    end,
    { function() return poly1305.finish(st) end, 500 },
  })
end

-- Compare without returning early, so timing does not reveal where a
-- forged tag first differs.
local function equal(a, b)
  if #a ~= #b then return false end
  local diff = 0
  for i = 1, #a do diff = diff | (a:byte(i) ~ b:byte(i)) end
  return diff == 0
end

local function check(key, nonce)
  assert(#key == 32, "aead: key must be 32 bytes")
  assert(#nonce == 12, "aead: nonce must be 12 bytes")
end

function M.seal_task(key, nonce, plaintext, aad)
  check(key, nonce)
  local ct
  return task.seq({
    function() return xor_task(key, nonce, plaintext) end,
    function(result)
      ct = result
      return tag_task(key, nonce, aad or "", ct)
    end,
    function(tag) return ct .. tag end,
  })
end

-- Result: the plaintext, or false if the tag does not verify.
function M.open_task(key, nonce, sealed, aad)
  check(key, nonce)
  if #sealed < TAG_LEN then return task.value(false) end
  local ct, tag = sealed:sub(1, -TAG_LEN - 1), sealed:sub(-TAG_LEN)
  return task.seq({
    -- Check the tag (computed here rather than with plc's decrypt, which
    -- compares tags with ==) before decrypting anything.
    function() return tag_task(key, nonce, aad or "", ct) end,
    function(expected)
      if not equal(expected, tag) then return false end
      return xor_task(key, nonce, ct)
    end,
  })
end

function M.seal(key, nonce, plaintext, aad)
  return task.sync(M.seal_task(key, nonce, plaintext, aad))
end

function M.open(key, nonce, sealed, aad)
  return task.sync(M.open_task(key, nonce, sealed, aad)) or nil
end

function M.label_nonce(label)
  assert(#label == 8, "aead: label must be 8 bytes")
  return "\0\0\0\0" .. label
end

function M.counter_nonce(n)
  return string.pack("<I8", n) .. "\0\0\0\0"
end

-- HAP (AirPlay 2) blocks: 4 zero bytes, then the 8-byte little-endian
-- counter (pyatv Chacha20Cipher with an 8-byte nonce).
function M.hap_nonce(n)
  return "\0\0\0\0" .. string.pack("<I8", n)
end

return M
