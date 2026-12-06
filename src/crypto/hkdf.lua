-- HKDF with HMAC-SHA-512 (RFC 5869).
--
--   hkdf.derive(ikm, salt, info, length) -> length bytes
--   hkdf.key(salt, info, secret)         -> 32 bytes; same as pyatv's
--                                           hkdf_expand(salt, info, secret)

local sha512 = require("crypto.sha512")

local M = {}

local HASH_LEN = 64

function M.derive(ikm, salt, info, length)
  if length > 255 * HASH_LEN then error("hkdf: length too large") end
  if salt == nil or salt == "" then salt = ("\0"):rep(HASH_LEN) end
  local prk = sha512.hmac(salt, ikm)
  local out, block = {}, ""
  for i = 1, math.ceil(length / HASH_LEN) do
    block = sha512.hmac(prk, block .. (info or "") .. string.char(i))
    out[i] = block
  end
  return table.concat(out):sub(1, length)
end

function M.key(salt, info, secret)
  return M.derive(secret, salt, info, 32)
end

-- Lua instructions for M.key on an ikm of n bytes (default 64), for task
-- cost accounting: one extract and one expand HMAC.
function M.key_cost(n)
  return sha512.hmac_cost(n or 64) + sha512.hmac_cost(100) + 500
end

return M
