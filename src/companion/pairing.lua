-- Companion pair-setup (PIN, once per Apple TV) and pair-verify (every
-- connect), following pyatv 0.18.0 (protocols/companion/auth.py,
-- auth/hap_srp.py). Messages are built and checked here; sending and
-- receiving is the caller's job. Heavy steps are tasks (see task.lua).
--
-- Pair-setup:
--   local s = pairing.setup()
--   s:m1()                -> frame bytes (PS_Start)
--   s:on_m2(msg)          -> true | nil, err      (msg: decoded OPACK dict)
--   s:m3_task(pin)        -> task: frame bytes, or false with s.err
--   s:on_m4(msg)          -> true | nil, "Wrong PIN"
--   s:m5_task()           -> task: frame bytes
--   s:m6_task(msg)        -> task: credentials table, or false with s.err
--
-- Pair-verify:
--   local v = pairing.verify(creds)   (see companion/credentials.lua)
--   v:m1_task()           -> task: frame bytes (PV_Start)
--   v:m2_task(msg)        -> task: frame bytes for M3, or false with v.err
--   v:on_m4(msg)          -> true | nil, "Pair required"
--   v:keys()              -> out_key, in_key   (for companion/session.lua)
--
-- Unlike pyatv, this checks the Apple TV's SRP proof (setup M4) and its
-- signature in setup M6.
--
-- M5 carries our display name (TLV 0x11, an OPACK {name = ...}), which the
-- Apple TV shows under Settings > Remotes and Devices.
--
-- AirPlay 2 uses the same exchange over HTTP (pyatv
-- protocols/airplay/auth/hap.py): pairing.setup({ airplay = true }) and
-- pairing.verify(creds, { airplay = true }) produce and accept raw TLV8
-- bodies instead of frames, and the verify keeps the shared secret for
--   v:derive_task(salt, out_info, in_info) -> task: { out, in } keys
-- (HKDF-SHA512, as pyatv's verify2) for the control and channel connections.

local task = require("task")
local srp = require("crypto.srp")
local ed25519 = require("crypto.ed25519")
local x25519 = require("crypto.x25519")
local hkdf = require("crypto.hkdf")
local aead = require("crypto.aead")
local tlv8 = require("codec.tlv8")
local opack = require("codec.opack")
local frame = require("codec.frame")
local random = require("runtime.random")

local M = {}

M.DISPLAY_NAME = "The Q-SYS IP Plugin"

local T = tlv8.T

-- Instruction costs of the small synchronous parts of a step: TLV/OPACK
-- encoding and decoding, and ChaCha20-Poly1305 on under 300 bytes (measured:
-- about 20,000 for a seal of 150 bytes). HKDF is costed with hkdf.key_cost,
-- which is large on a PC (pure-Lua SHA-512) and tiny on the Core.
local CODEC = 10000
local AEAD = 25000
local HKDF = hkdf.key_cost()

-- Next transaction id: pyatv starts at a random 16-bit value.
local next_x = (string.unpack("<I2", random.bytes(2)))
local function xid()
  next_x = next_x + 1
  return next_x
end

-- Frame bytes for an auth message: OPACK dict {_pd = tlv, <extra>, _x}.
local function auth_frame(frame_type, tlv_items, extra_key, extra_value)
  local d = opack.dict()
  d._pd = opack.bytes(tlv8.encode(tlv_items))
  if extra_key then d[extra_key] = extra_value end
  d._x = xid()
  local payload = opack.encode(d)
  return frame.header(frame_type, #payload) .. payload
end

-- The TLV8 pairing data of a received message (an OPACK dict, or for AirPlay
-- the raw TLV8 body), or nil, err.
local function pairing_data(msg)
  if type(msg) == "string" then return tlv8.decode(msg) end
  local pd = type(msg) == "table" and msg._pd
  if opack.kind(pd) ~= "bytes" then return nil, "no pairing data in message" end
  local items, err = tlv8.decode(pd.data)
  if not items then return nil, err end
  return items
end

local function error_code(items)
  local e = items[T.error]
  return e and e:byte(1) or nil
end

-- A UUID-format string from 16 random bytes (version 4 layout).
local function uuid()
  local b = { random.bytes(16):byte(1, 16) }
  b[7] = (b[7] & 0x0F) | 0x40
  b[9] = (b[9] & 0x3F) | 0x80
  local h = {}
  for i = 1, 16 do h[i] = string.format("%02x", b[i]) end
  local s = table.concat(h)
  return s:sub(1, 8) .. "-" .. s:sub(9, 12) .. "-" .. s:sub(13, 16) .. "-" .. s:sub(17, 20) .. "-" .. s:sub(21, 32)
end

-- A message to send: a Companion auth frame, or for AirPlay the TLV8 alone.
local function wrap(self, frame_type, tlv_items, extra_key, extra_value)
  if self.airplay then return tlv8.encode(tlv_items) end
  return auth_frame(frame_type, tlv_items, extra_key, extra_value)
end

---------------------------------------------------------------- pair-setup

local Setup = {}
Setup.__index = Setup

function M.setup(opts)
  return setmetatable({ airplay = opts and opts.airplay }, Setup)
end

function Setup:m1()
  return wrap(self, frame.T.ps_start, { { T.method, "\0" }, { T.state, "\1" } }, "_pwTy", 1)
end

function Setup:on_m2(msg)
  local items, err = pairing_data(msg)
  if not items then return nil, err end
  local code = error_code(items)
  if code then
    return nil, code == 6 and "Apple TV is busy or pairing is not available"
      or ("Apple TV refused pairing (error " .. code .. ")")
  end
  self.salt, self.B = items[T.salt], items[T.public_key]
  if not self.salt or not self.B then return nil, "pairing M2 missing salt or key" end
  return true
end

function Setup:m3_task(pin)
  -- Like pyatv, the long-term Ed25519 seed doubles as the SRP secret a.
  self.ltsk = random.bytes(32)
  return task.seq({
    function() return srp.client_task("Pair-Setup", tostring(pin), self.ltsk) end,
    function(client)
      self.client = client
      return client:process_task(self.B, self.salt)
    end,
    { function(m1)
        if not m1 then
          self.err = self.client.err or "SRP failed"
          return false
        end
        return wrap(self, frame.T.ps_next, {
          { T.state, "\3" },
          { T.public_key, self.client:public_key() },
          { T.proof, m1 },
        }, "_pwTy", 1)
      end, CODEC },
  })
end

function Setup:on_m4(msg)
  local items, err = pairing_data(msg)
  if not items then return nil, err end
  if error_code(items) then return nil, "Wrong PIN" end
  local proof = items[T.proof]
  if not proof or not self.client:verify_server(proof) then return nil, "Wrong PIN" end
  return true
end

function Setup:m5_task()
  local K = self.client.K
  local controller_x
  self.pairing_id = uuid()
  local public
  return task.seq({
    { function() self.session_key = hkdf.key("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", K) end, HKDF },
    { function()
        controller_x = hkdf.key("Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", K)
      end, HKDF },
    function() return ed25519.public_key_task(self.ltsk) end,
    function(pub)
      public = pub
      return ed25519.sign_task(self.ltsk, controller_x .. self.pairing_id .. public)
    end,
    { function(signature)
        local name = opack.dict()
        name.name = M.DISPLAY_NAME
        local inner = tlv8.encode({
          { T.identifier, self.pairing_id },
          { T.public_key, public },
          { T.signature, signature },
          { T.name, opack.encode(name) },
        })
        local encrypted = aead.seal(self.session_key, aead.label_nonce("PS-Msg05"), inner)
        return wrap(self, frame.T.ps_next, { { T.state, "\5" }, { T.encrypted_data, encrypted } }, "_pwTy", 1)
      end, AEAD + CODEC },
  })
end

function Setup:m6_task(msg)
  local items, err = pairing_data(msg)
  if not items then
    self.err = err
    return task.value(false)
  end
  if error_code(items) then
    self.err = "Apple TV refused pairing (error " .. error_code(items) .. ")"
    return task.value(false)
  end
  local atv_id, atv_ltpk, signature
  return task.seq({
    { function()
        local inner = aead.open(self.session_key, aead.label_nonce("PS-Msg06"), items[T.encrypted_data] or "")
        if not inner then self.err = "pairing M6 did not decrypt"; return end
        local sub = tlv8.decode(inner)
        atv_id, atv_ltpk, signature = sub and sub[T.identifier], sub and sub[T.public_key], sub and sub[T.signature]
        if not atv_id or not atv_ltpk or #atv_ltpk ~= 32 or not signature then
          self.err = "pairing M6 incomplete"
        end
      end, AEAD + CODEC },
    { function()
        if self.err then return end
        local accessory_x = hkdf.key("Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info", self.client.K)
        return ed25519.verify_task(atv_ltpk, accessory_x .. atv_id .. atv_ltpk, signature)
      end, HKDF },
    function(ok)
      if self.err then return false end
      if not ok then
        self.err = "Apple TV signature invalid"
        return false
      end
      return { ltpk = atv_ltpk, ltsk = self.ltsk, atv_id = atv_id, client_id = self.pairing_id }
    end,
  })
end

---------------------------------------------------------------- pair-verify

local Verify = {}
Verify.__index = Verify

function M.verify(creds, opts)
  return setmetatable({ creds = creds, airplay = opts and opts.airplay }, Verify)
end

function Verify:m1_task()
  self.secret = random.bytes(32)
  return task.seq({
    function() return x25519.public_key_task(self.secret) end,
    { function(pub)
        self.public = pub
        return wrap(self, frame.T.pv_start, { { T.state, "\1" }, { T.public_key, pub } }, "_auTy", 4)
      end, CODEC },
  })
end

function Verify:m2_task(msg)
  local items, err = pairing_data(msg)
  if not items then
    self.err = err
    return task.value(false)
  end
  if error_code(items) then
    self.err = "Pair required"
    return task.value(false)
  end
  local atv_public, encrypted = items[T.public_key], items[T.encrypted_data]
  if not atv_public or #atv_public ~= 32 or not encrypted then
    self.err = "pair-verify M2 incomplete"
    return task.value(false)
  end
  local creds = self.creds
  local shared, key
  return task.seq({
    function() return x25519.shared_task(self.secret, atv_public) end,
    { function(result)
        shared = result
        self.shared = shared
        key = hkdf.key("Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", shared)
      end, HKDF },
    { function()
        local inner = aead.open(key, aead.label_nonce("PV-Msg02"), encrypted)
        local sub = inner and tlv8.decode(inner)
        if not sub or not sub[T.identifier] or not sub[T.signature] then
          self.err = "Pair required"
          return
        end
        if sub[T.identifier] ~= creds.atv_id then
          self.err = "Pair required (different Apple TV)"
          return
        end
        return ed25519.verify_task(creds.ltpk, atv_public .. sub[T.identifier] .. self.public, sub[T.signature])
      end, AEAD + CODEC },
    function(ok)
      if self.err then return end
      if not ok then
        self.err = "Apple TV signature invalid"
        return
      end
      return ed25519.sign_task(creds.ltsk, self.public .. creds.client_id .. atv_public)
    end,
    { function(signature)
        if self.err then return false end
        local inner = tlv8.encode({ { T.identifier, creds.client_id }, { T.signature, signature } })
        self.m3_enc = aead.seal(key, aead.label_nonce("PV-Msg03"), inner)
      end, AEAD + CODEC },
    { function()
        if self.err or self.airplay then return end
        self.out_key = hkdf.key("", "ClientEncrypt-main", shared)
      end, HKDF },
    { function()
        if self.err then return false end
        if not self.airplay then self.in_key = hkdf.key("", "ServerEncrypt-main", shared) end
        return wrap(self, frame.T.pv_next, { { T.state, "\3" }, { T.encrypted_data, self.m3_enc } })
      end, HKDF + CODEC },
  })
end

function Verify:derive_task(salt, out_info, in_info)
  local keys = {}
  return task.seq({
    { function() keys.out = hkdf.key(salt, out_info, self.shared) end, HKDF },
    { function() keys["in"] = hkdf.key(salt, in_info, self.shared); return keys end, HKDF },
  })
end

function Verify:on_m4(msg)
  local items, err = pairing_data(msg)
  if not items then return nil, err end
  if error_code(items) then return nil, "Pair required" end
  return true
end

function Verify:keys()
  return self.out_key, self.in_key
end

return M
