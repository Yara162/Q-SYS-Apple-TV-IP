local t = require("lib.t")
local task = require("task")
local pairing = require("companion.pairing")
local random = require("runtime.random")
local opack = require("codec.opack")
local tlv8 = require("codec.tlv8")
local frame = require("codec.frame")
local x25519 = require("crypto.x25519")
local ed25519 = require("crypto.ed25519")
local hkdf = require("crypto.hkdf")
local aead = require("crypto.aead")
local H = t.unhex
local T = tlv8.T

local srp_v = dofile("tests/vectors/srp.lua")[1]

-- Split frame bytes into type and decoded OPACK message.
local function open_frame(bytes)
  local r = frame.reader()
  r:push(bytes)
  local ty, _, payload = r:next()
  t.eq(r:next(), nil, "exactly one frame")
  return ty, (opack.decode(payload))
end

local function pd(msg) return tlv8.decode(msg._pd.data) end

local function message(items, extra)
  local d = opack.dict()
  d._pd = opack.bytes(tlv8.encode(items))
  for k, v in pairs(extra or {}) do d[k] = v end
  return d
end

-- Deterministic "random" bytes for the parts of the test that need them.
local function fixed_random(queue)
  random.set_source(function(n)
    local s = table.remove(queue, 1)
    assert(s and #s == n, "unexpected random request of " .. n .. " bytes")
    return s
  end)
end

---------------------------------------------------------------- pair-verify

local ATV_SEED = ("\5"):rep(32)
local ATV_LTPK = ed25519.public_key(ATV_SEED)
local ATV_ID = "5D797FD3-3538-427E-A47B-A32FC6CF3A6A"
local OUR_SEED = ("\6"):rep(32)
local OUR_LTPK = ed25519.public_key(OUR_SEED)
local CREDS = { ltpk = ATV_LTPK, ltsk = OUR_SEED, atv_id = ATV_ID, client_id = "0a0b0c0d-1111-2222-3333-444455556666" }
local ATV_EPH = ("\7"):rep(32)

-- The Apple TV's side of verify M2, given our M1 public key.
local function atv_m2(client_pub, opts)
  opts = opts or {}
  local atv_pub = x25519.public_key(ATV_EPH)
  local shared = x25519.shared(ATV_EPH, client_pub)
  local key = hkdf.key("Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", shared)
  local id = opts.id or ATV_ID
  local sig = ed25519.sign(ATV_SEED, atv_pub .. id .. client_pub)
  if opts.bad_signature then sig = string.char(sig:byte(1) ~ 1) .. sig:sub(2) end
  local enc = aead.seal(key, aead.label_nonce("PV-Msg02"), tlv8.encode({ { T.identifier, id }, { T.signature, sig } }))
  return message({ { T.state, "\2" }, { T.public_key, atv_pub }, { T.encrypted_data, enc } }), shared, key, atv_pub
end

t.test("pair-verify: M1, M2 -> M3 accepted by the Apple TV side, matching keys", function()
  local v = pairing.verify(CREDS)
  local ty, m1 = open_frame(task.sync(v:m1_task()))
  t.eq(ty, frame.T.pv_start)
  t.eq(m1._auTy, 4)
  t.ok(math.type(m1._x) == "integer", "_x present")
  local items = pd(m1)
  t.eq(items[T.state], "\1")
  local client_pub = items[T.public_key]
  t.eq(#client_pub, 32)

  local m2, shared, key, atv_pub = atv_m2(client_pub)
  local m3_bytes = task.sync(v:m2_task(m2))
  t.ok(m3_bytes, v.err)
  local ty3, m3 = open_frame(m3_bytes)
  t.eq(ty3, frame.T.pv_next)
  local items3 = pd(m3)
  t.eq(items3[T.state], "\3")
  local inner = tlv8.decode(aead.open(key, aead.label_nonce("PV-Msg03"), items3[T.encrypted_data]))
  t.eq(inner[T.identifier], CREDS.client_id)
  t.eq(ed25519.verify(OUR_LTPK, client_pub .. CREDS.client_id .. atv_pub, inner[T.signature]), true,
    "Apple TV side accepts our signature")

  t.eq(v:on_m4(message({ { T.state, "\4" } })), true)
  local out_key, in_key = v:keys()
  t.eq(out_key, hkdf.key("", "ClientEncrypt-main", shared))
  t.eq(in_key, hkdf.key("", "ServerEncrypt-main", shared))
end)

t.test("pair-verify rejects a bad Apple TV signature", function()
  local v = pairing.verify(CREDS)
  local _, m1 = open_frame(task.sync(v:m1_task()))
  local m2 = atv_m2(pd(m1)[T.public_key], { bad_signature = true })
  t.eq(task.sync(v:m2_task(m2)), false)
  t.eq(v.err, "Apple TV signature invalid")
end)

t.test("pair-verify rejects a different Apple TV", function()
  local v = pairing.verify(CREDS)
  local _, m1 = open_frame(task.sync(v:m1_task()))
  local m2 = atv_m2(pd(m1)[T.public_key], { id = "OTHER" })
  t.eq(task.sync(v:m2_task(m2)), false)
  t.eq(v.err, "Pair required (different Apple TV)")
end)

t.test("pair-verify maps error TLVs to Pair required", function()
  local v = pairing.verify(CREDS)
  task.sync(v:m1_task())
  t.eq(task.sync(v:m2_task(message({ { T.state, "\2" }, { T.error, "\2" } }))), false)
  t.eq(v.err, "Pair required")
  local ok, err = v:on_m4(message({ { T.state, "\4" }, { T.error, "\2" } }))
  t.eq(ok, nil); t.eq(err, "Pair required")
end)

t.test("pair-verify tasks fit the Core's execution cap", function()
  local v = pairing.verify(CREDS)
  local m1_bytes, c1, l1 = t.capped(v:m1_task())
  local _, m1 = open_frame(m1_bytes)
  local m3, c2, l2 = t.capped(v:m2_task((atv_m2(pd(m1)[T.public_key]))))
  t.ok(m3, v.err)
  t.ok(l1 < 150000 and l2 < 150000, "largest " .. l1 .. ", " .. l2)
  print("      pair-verify: " .. (c1 + c2) .. " timer callbacks")
end)

---------------------------------------------------------------- pair-setup

t.test("pair-setup M1 is PS_Start with method 0, state 1, _pwTy 1", function()
  local ty, m1 = open_frame(pairing.setup():m1())
  t.eq(ty, frame.T.ps_start)
  t.eq(m1._pwTy, 1)
  local items = pd(m1)
  t.eq(items[T.method], "\0"); t.eq(items[T.state], "\1")
end)

t.test("pair-setup M2 errors are reported", function()
  local ok, err = pairing.setup():on_m2(message({ { T.state, "\2" }, { T.error, "\6" } }))
  t.eq(ok, nil); t.eq(err, "Apple TV is busy or pairing is not available")
end)

-- A full setup through M6 using the srptools transcript for M2..M4 and our
-- own primitives for the Apple TV's side of M5/M6.
local function setup_through_m4()
  local s = pairing.setup()
  t.eq(s:on_m2(message({ { T.state, "\2" }, { T.salt, H(srp_v.salt) }, { T.public_key, H(srp_v.B) } })), true)
  fixed_random({ H(srp_v.a) })
  local m3_bytes = task.sync(s:m3_task(srp_v.pin))
  random.set_source(nil)
  return s, m3_bytes
end

t.test("pair-setup M3 carries srptools' A and M1", function()
  local _, m3_bytes = setup_through_m4()
  local ty, m3 = open_frame(m3_bytes)
  t.eq(ty, frame.T.ps_next)
  t.eq(m3._pwTy, 1)
  local items = pd(m3)
  t.eq(items[T.state], "\3")
  t.eq(items[T.public_key], H(srp_v.A))
  t.eq(items[T.proof], H(srp_v.M1))
end)

t.test("pair-setup M4: right proof accepted, wrong proof or error is Wrong PIN", function()
  local s = setup_through_m4()
  local m2 = H(srp_v.M2)
  local ok, err = s:on_m4(message({ { T.state, "\4" }, { T.proof, string.char(m2:byte(1) ~ 1) .. m2:sub(2) } }))
  t.eq(ok, nil); t.eq(err, "Wrong PIN")
  ok, err = s:on_m4(message({ { T.state, "\4" }, { T.error, "\2" } }))
  t.eq(ok, nil); t.eq(err, "Wrong PIN")
  t.eq(s:on_m4(message({ { T.state, "\4" }, { T.proof, m2 } })), true)
end)

t.test("pair-setup M5 and M6 produce credentials the Apple TV side agrees with", function()
  local s = setup_through_m4()
  t.eq(s:on_m4(message({ { T.state, "\4" }, { T.proof, H(srp_v.M2) } })), true)
  local K = H(srp_v.K)
  local session_key = hkdf.key("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", K)

  -- M5: the Apple TV side decrypts it and checks our signature.
  local ty, m5 = open_frame(task.sync(s:m5_task()))
  t.eq(ty, frame.T.ps_next)
  local items = pd(m5)
  t.eq(items[T.state], "\5")
  local inner = tlv8.decode(aead.open(session_key, aead.label_nonce("PS-Msg05"), items[T.encrypted_data]))
  local pairing_id, our_pub = inner[T.identifier], inner[T.public_key]
  t.eq(#pairing_id, 36)
  t.eq(opack.decode(inner[T.name]).name, "The Q-SYS IP Plugin", "display name for Remotes and Devices")
  t.eq(our_pub, ed25519.public_key(H(srp_v.a)))
  local controller_x = hkdf.key("Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", K)
  t.eq(ed25519.verify(our_pub, controller_x .. pairing_id .. our_pub, inner[T.signature]), true)

  -- M6 from the Apple TV side.
  local accessory_x = hkdf.key("Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info", K)
  local sig = ed25519.sign(ATV_SEED, accessory_x .. ATV_ID .. ATV_LTPK)
  local enc = aead.seal(session_key, aead.label_nonce("PS-Msg06"),
    tlv8.encode({ { T.identifier, ATV_ID }, { T.public_key, ATV_LTPK }, { T.signature, sig } }))
  local creds = task.sync(s:m6_task(message({ { T.state, "\6" }, { T.encrypted_data, enc } })))
  t.ok(creds, s.err)
  t.eq(creds.ltpk, ATV_LTPK)
  t.eq(creds.atv_id, ATV_ID)
  t.eq(creds.ltsk, H(srp_v.a))
  t.eq(creds.client_id, pairing_id)
end)

t.test("pair-setup M6 with a bad signature is rejected", function()
  local s = setup_through_m4()
  s:on_m4(message({ { T.state, "\4" }, { T.proof, H(srp_v.M2) } }))
  task.sync(s:m5_task())
  local K = H(srp_v.K)
  local session_key = hkdf.key("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", K)
  local enc = aead.seal(session_key, aead.label_nonce("PS-Msg06"),
    tlv8.encode({ { T.identifier, ATV_ID }, { T.public_key, ATV_LTPK }, { T.signature, ("\0"):rep(64) } }))
  t.eq(task.sync(s:m6_task(message({ { T.state, "\6" }, { T.encrypted_data, enc } }))), false)
  t.eq(s.err, "Apple TV signature invalid")
end)

t.test("pair-setup tasks fit the Core's execution cap", function()
  local s = pairing.setup()
  s:on_m2(message({ { T.state, "\2" }, { T.salt, H(srp_v.salt) }, { T.public_key, H(srp_v.B) } }))
  local m3, c1, l1 = t.capped(s:m3_task(srp_v.pin))
  t.ok(m3, s.err)
  t.ok(l1 < 150000, "largest " .. l1)
  print("      pair-setup M3: " .. c1 .. " timer callbacks")
end)

---------------------------------------------------------------- AirPlay mode

t.test("AirPlay pair-setup M1 is a raw TLV body (method 0, state 1)", function()
  local body = pairing.setup({ airplay = true }):m1()
  t.eq(body, tlv8.encode({ { T.method, "\0" }, { T.state, "\1" } }))
end)

t.test("AirPlay pair-verify sends raw TLV and derives pyatv's channel keys", function()
  local v = pairing.verify(CREDS, { airplay = true })
  local m1 = tlv8.decode(task.sync(v:m1_task()))
  t.eq(m1[T.state], "\1")
  local m2, shared, key = atv_m2(m1[T.public_key])
  local m3 = task.sync(v:m2_task(m2._pd.data)) -- the HTTP body: TLV8 only
  t.ok(m3, v.err)
  local items = tlv8.decode(m3)
  t.eq(items[T.state], "\3")
  local inner = tlv8.decode(aead.open(key, aead.label_nonce("PV-Msg03"), items[T.encrypted_data]))
  t.eq(inner[T.identifier], CREDS.client_id)
  t.eq(v:on_m4(tlv8.encode({ { T.state, "\4" } })), true)
  local keys = task.sync(v:derive_task("Control-Salt", "Control-Write-Encryption-Key", "Control-Read-Encryption-Key"))
  t.eq(keys.out, hkdf.key("Control-Salt", "Control-Write-Encryption-Key", shared))
  t.eq(keys["in"], hkdf.key("Control-Salt", "Control-Read-Encryption-Key", shared))
end)
