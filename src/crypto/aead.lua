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

local M = {}

local TAG_LEN = 16

local function pad16(s) return ("\0"):rep((16 - #s % 16) % 16) end

function M.seal(key, nonce, plaintext, aad)
  assert(#key == 32, "aead: key must be 32 bytes")
  assert(#nonce == 12, "aead: nonce must be 12 bytes")
  local ct, tag = plc_aead.encrypt(aad or "", key, nonce:sub(5), nonce:sub(1, 4), plaintext)
  return ct .. tag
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
  -- Compute the expected tag here rather than calling plc's decrypt, which
  -- compares tags with ==.
  local otk = plc_aead.poly_keygen(key, nonce)
  aad = aad or ""
  local mac_data = aad .. pad16(aad) .. ct .. pad16(ct)
    .. string.pack("<I8", #aad) .. string.pack("<I8", #ct)
  if not equal(poly1305.auth(mac_data, otk), tag) then return nil end
  return chacha20.encrypt(key, 1, nonce, ct)
end

function M.label_nonce(label)
  assert(#label == 8, "aead: label must be 8 bytes")
  return "\0\0\0\0" .. label
end

function M.counter_nonce(n)
  return string.pack("<I8", n) .. "\0\0\0\0"
end

return M
