-- SRP-6a client for HomeKit-style pair-setup: RFC 5054 3072-bit group,
-- generator 5, SHA-512. Byte-for-byte compatible with srptools 1.0.1 as
-- pyatv uses it, which differs from a "padded" SRP in places: wherever
-- srptools hashes an integer it uses minimal big-endian bytes (no leading
-- zeros). Only k and u use padding to the 384-byte modulus width.
--
--   local c = srp.client("Pair-Setup", pin, a_bytes)  -- a: 32 random bytes
--   c:public_key()                -> A, minimal big-endian bytes (as pyatv sends)
--   c:process(B, salt)            -> M1 (64 bytes), or nil, "invalid B"
--                                    also sets c.K (64-byte session key)
--   c:verify_server(M2)           -> true if the Apple TV's proof matches
--   srp.client_task(...), c:process_task(B, salt)
--       the same as resumable tasks (see task.lua) for the Q-SYS Core; the
--       process task's result is M1, or false with c.err set
--
-- Values:  k  = H(N | PAD(g))           x = H(salt | H(I ":" P))
--          u  = H(PAD(A) | PAD(B))      S = (B - k*g^x)^(a + u*x) mod N
--          K  = H(S)
--          M1 = H(H(N) xor H(g) | H(I) | salt | A | B | K)
--          M2 = H(A | M1 | K)

local bigint = require("crypto.bigint")
local sha512 = require("crypto.sha512")
local task = require("task")

local H = sha512.digest

local M = {}

local N_HEX = "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
  .. "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
  .. "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
  .. "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
  .. "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
  .. "9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
  .. "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
  .. "3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33"
  .. "A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7"
  .. "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864"
  .. "D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2"
  .. "08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF"

M.N = (N_HEX:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
local N_LEN = #M.N -- 384
local G = "\5"

local N = bigint.from_bytes(M.N)
local g = bigint.from_bytes(G)
local ctx -- Montgomery context, built on first use (takes a few ms)

local function pad(s) return ("\0"):rep(N_LEN - #s) .. s end
local function strip(s)
  local rest = s:match("^\0*(.-)$")
  return rest ~= "" and rest or "\0"
end
local function minimal(n) return bigint.to_bytes(n) end

local function xor(a, b)
  local out = {}
  for i = 1, #a do out[i] = string.char(a:byte(i) ~ b:byte(i)) end
  return table.concat(out)
end

local Client = {}
Client.__index = Client

function M.client_task(username, password, a_bytes)
  local self = setmetatable({}, Client)
  self.I = username
  self.P = tostring(password)
  self.a = bigint.from_bytes(a_bytes)
  return task.seq({
    function() if not ctx then return bigint.mont_task(M.N) end end,
    function(new_ctx)
      ctx = ctx or new_ctx
      return ctx:modpow_task(g, self.a)
    end,
    function(A)
      self.A = A
      return self
    end,
  })
end

function M.client(username, password, a_bytes)
  return task.sync(M.client_task(username, password, a_bytes))
end

function Client:public_key()
  return minimal(self.A)
end

function Client:process_task(B_bytes, salt)
  local B = bigint.from_bytes(B_bytes)
  if bigint.cmp(B, {0}) == 0 or bigint.cmp(B, N) >= 0 then
    self.err = "invalid B"
    return task.value(false)
  end
  local A_min, B_min = minimal(self.A), minimal(B)
  local k, x, u, kv
  local HASH = sha512.cost
  return task.seq({
    { function()
        k = bigint.from_bytes(H(M.N .. pad(G)))
        x = bigint.from_bytes(H(salt .. H(self.I .. ":" .. self.P)))
        u = bigint.from_bytes(H(pad(A_min) .. pad(B_min)))
      end, 2 * HASH(2 * N_LEN) + 2 * HASH(64) + 5000 },
    -- v = g^x, then k * v mod N
    function() return ctx:modpow_task(g, x) end,
    function(v) return ctx:modmul_task(k, v) end,
    -- S = (B - k * v)^(a + u * x) mod N
    { function(result)
        kv = result
        local base
        if bigint.cmp(B, kv) >= 0 then
          base = bigint.sub(B, kv)
        else
          base = bigint.sub(bigint.add(B, N), kv)
        end
        return ctx:modpow_task(base, bigint.add(self.a, bigint.mul(u, x)))
      end, 40000 },
    { function(S)
        self.K = H(minimal(S))
        local hn_xor_hg = strip(xor(H(M.N), H(G)))
        self.M1 = H(hn_xor_hg .. strip(H(self.I)) .. salt .. A_min .. B_min .. self.K)
        return self.M1
      end, 4 * HASH(N_LEN) + HASH(4 * N_LEN) + 10000 },
  })
end

function Client:process(B_bytes, salt)
  local m1 = task.sync(self:process_task(B_bytes, salt))
  if not m1 then return nil, self.err end
  return m1
end

function Client:verify_server(M2)
  if not self.M1 then return false end
  local expected = H(minimal(self.A) .. self.M1 .. self.K)
  if #M2 ~= #expected then return false end
  local diff = 0
  for i = 1, #expected do diff = diff | (expected:byte(i) ~ M2:byte(i)) end
  return diff == 0
end

return M
