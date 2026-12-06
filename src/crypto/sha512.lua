-- SHA-512 and HMAC-SHA-512.
--
-- On a Q-SYS Core the native Crypto library is used when it passes a
-- known-answer self-test at load time; otherwise (plain Lua, or a native
-- call that behaves unexpectedly) the vendored pure-Lua SHA-512 is used.
--
--   sha512.digest(msg)      -> 64-byte binary string
--   sha512.hmac(key, msg)   -> 64-byte binary string
--   sha512.native           -> true if the Q-SYS Crypto library is in use

local plc_sha2 = require("vendor.plc.sha2")
local sched = require("sched")

local M = {}

local BLOCK = 128

local function pure_hmac(key, msg)
  if #key > BLOCK then key = plc_sha2.sha512(key) end
  key = key .. ("\0"):rep(BLOCK - #key)
  local ipad = key:gsub(".", function(c) return string.char(c:byte() ~ 0x36) end)
  local opad = key:gsub(".", function(c) return string.char(c:byte() ~ 0x5c) end)
  return plc_sha2.sha512(opad .. plc_sha2.sha512(ipad .. msg))
end

-- Known answers used to accept the native implementation.
local ABC = plc_sha2.sha512("abc")
local HMAC_JEFE = pure_hmac("Jefe", "what do ya want for nothing?")

local function unhex_if_hex(s)
  if type(s) == "string" and #s == 128 and s:match("^%x+$") then
    return (s:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
  end
  return s
end

-- CONFIRM ON CORE: Crypto.Digest("sha512", data) and
-- Crypto.HMAC("sha512", key, data) signatures and output encoding (binary or
-- hex). The self-test below decides, so a mismatch only costs speed.
local native_digest, native_hmac
if type(Crypto) == "table" and Crypto.Digest and Crypto.HMAC then
  local ok1, d = pcall(Crypto.Digest, "sha512", "abc")
  local ok2, h = pcall(Crypto.HMAC, "sha512", "Jefe", "what do ya want for nothing?")
  if ok1 and unhex_if_hex(d) == ABC and ok2 and unhex_if_hex(h) == HMAC_JEFE then
    native_digest = function(msg) return unhex_if_hex(Crypto.Digest("sha512", msg)) end
    native_hmac = function(key, msg) return unhex_if_hex(Crypto.HMAC("sha512", key, msg)) end
  end
end

M.native = native_digest ~= nil

-- Reserve the scheduler budget before hashing. The pure-Lua SHA-512 costs
-- about 44 Lua instructions per byte plus 6,000 per call (measured); the
-- native one runs in C and costs a handful.
local function pure_cost(n) return 44 * n + 6000 end

if M.native then
  M.digest = function(msg) sched.tick(20); return native_digest(msg) end
  M.hmac = function(key, msg) sched.tick(20); return native_hmac(key, msg) end
else
  M.digest = function(msg) sched.tick(pure_cost(#msg)); return plc_sha2.sha512(msg) end
  M.hmac = function(key, msg)
    sched.tick(2 * pure_cost(#msg + 256))
    return pure_hmac(key, msg)
  end
end

return M
