-- ChaCha20-Poly1305 AEAD (RFC 8439) and the two nonce layouts Companion uses.
--
--   aead.seal(key, nonce12, plaintext, aad)  -> ciphertext .. 16-byte tag
--   aead.open(key, nonce12, sealed, aad)     -> plaintext, or nil if the tag
--                                               does not verify
--   aead.label_nonce("PS-Msg05")             -> "\0\0\0\0PS-Msg05"
--       pairing messages (pyatv Chacha20Cipher8byteNonce)
--   aead.counter_nonce(n)                    -> 8-byte little-endian n, then
--       4 zero bytes; encrypted session frames (pyatv Chacha20Cipher with
--       nonce_length=12: the counter as a 12-byte little-endian integer)

local plc_aead = require("vendor.plc.aead_chacha_poly")
local chacha20 = require("vendor.plc.chacha20")
local poly1305 = require("vendor.plc.poly1305")
local sched = require("sched")

local M = {}

local TAG_LEN = 16

local function pad16(s) return ("\0"):rep((16 - #s % 16) % 16) end

-- Work in 1 KB chunks so large frames (an app list is ~3.5 KB) are split
-- across scheduler slices. Costs are Lua instructions, measured.
local CHUNK = 1024
local CHACHA_COST = 70 * CHUNK + 200
local POLY_COST = 8 * CHUNK + 100

-- ChaCha20 keystream XOR from block counter 1, chunk by chunk.
local function xor_stream(key, nonce, data)
  local out = {}
  for pos = 1, #data, CHUNK do
    sched.tick(CHACHA_COST)
    out[#out + 1] = chacha20.encrypt(key, 1 + (pos - 1) // 64, nonce, data:sub(pos, pos + CHUNK - 1))
  end
  return table.concat(out)
end

-- Poly1305 tag over aad and ciphertext (RFC 8439 section 2.8).
local function tag_of(key, nonce, aad, ct)
  local otk = plc_aead.poly_keygen(key, nonce)
  local mac_data = aad .. pad16(aad) .. ct .. pad16(ct)
    .. string.pack("<I8", #aad) .. string.pack("<I8", #ct)
  local st = poly1305.init(otk)
  -- update() needs 16-byte multiples except for the last piece; CHUNK is one.
  for pos = 1, #mac_data, CHUNK do
    sched.tick(POLY_COST)
    poly1305.update(st, mac_data:sub(pos, pos + CHUNK - 1))
  end
  return poly1305.finish(st)
end

function M.seal(key, nonce, plaintext, aad)
  assert(#key == 32, "aead: key must be 32 bytes")
  assert(#nonce == 12, "aead: nonce must be 12 bytes")
  local ct = xor_stream(key, nonce, plaintext)
  return ct .. tag_of(key, nonce, aad or "", ct)
end

-- Compare without returning early, so timing does not reveal where a
-- forged tag first differs.
local function equal(a, b)
  if #a ~= #b then return false end
  local diff = 0
  for i = 1, #a do diff = diff | (a:byte(i) ~ b:byte(i)) end
  return diff == 0
end

function M.open(key, nonce, sealed, aad)
  assert(#key == 32, "aead: key must be 32 bytes")
  assert(#nonce == 12, "aead: nonce must be 12 bytes")
  if #sealed < TAG_LEN then return nil end
  local ct, tag = sealed:sub(1, -TAG_LEN - 1), sealed:sub(-TAG_LEN)
  -- Compare tags here rather than calling plc's decrypt, which uses ==.
  if not equal(tag_of(key, nonce, aad or "", ct), tag) then return nil end
  return xor_stream(key, nonce, ct)
end

function M.label_nonce(label)
  assert(#label == 8, "aead: label must be 8 bytes")
  return "\0\0\0\0" .. label
end

function M.counter_nonce(n)
  return string.pack("<I8", n) .. "\0\0\0\0"
end

return M
