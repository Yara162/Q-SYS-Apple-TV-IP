-- Core check: runs each primitive against a known answer, the way the
-- plugin will run it on the Q-SYS Core: inside a coroutine that yields every
-- sched.BUDGET instructions and is resumed from Timer.CallAfter.
--
-- Built into dist/core-check.lua by tools/build_core_check.sh. Paste that
-- file into a Control Script on the Core and send back the debug output.
-- The Core's log timestamps give wall-clock time per job; the table gives
-- compute time (os.clock while running) and the number of slices.
-- Also runs under plain Lua 5.3 (no Timer: slices run back to back).

local sched = require("sched")
local sha512 = require("crypto.sha512")
local hkdf = require("crypto.hkdf")
local aead = require("crypto.aead")
local x25519 = require("crypto.x25519")
local ed25519 = require("crypto.ed25519")
local srp = require("crypto.srp")
local opack = require("codec.opack")
local srp_v = require("vectors.srp")[1]
local opack_v = require("vectors.opack")[1]

local function unhex(h)
  return (h:gsub("%s", ""):gsub("..", function(b) return string.char(tonumber(b, 16)) end))
end
local function hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local clock = os.clock
local rows, failures = {}, 0

local function check(name, cond)
  if not cond then failures = failures + 1 end
  print((cond and "PASS  " or "FAIL  ") .. name)
end

local key = ("k"):rep(32)
local seed = unhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
local srp_client

-- Each job runs in its own coroutine; returns a value passed to its check.
local jobs = {
  { "SHA-512 and HMAC (native: " .. tostring(sha512.native) .. ")", function()
      check("SHA-512", hex(sha512.digest("abc")):sub(1, 16) == "ddaf35a193617aba")
      check("HMAC-SHA-512", hex(sha512.hmac("Jefe", "what do ya want for nothing?")):sub(1, 16) == "164b7a7bfcf819e2")
    end },
  { "HKDF session key", function()
      check("HKDF", #hkdf.key("", "ClientEncrypt-main", key) == 32)
    end },
  { "AEAD seal + open, 64 B (key press frame)", function()
      local sealed = aead.seal(key, aead.counter_nonce(1), ("p"):rep(64), "\8\0\0\80")
      check("AEAD 64 B", aead.open(key, aead.counter_nonce(1), sealed, "\8\0\0\80") == ("p"):rep(64))
    end },
  { "AEAD seal + open, 3.5 KB (app list frame)", function()
      local plain = ("x"):rep(3506)
      local sealed = aead.seal(key, aead.counter_nonce(2), plain, "\8\0\13\194")
      check("AEAD 3.5 KB", aead.open(key, aead.counter_nonce(2), sealed, "\8\0\13\194") == plain)
      check("AEAD rejects tampering", aead.open(key, aead.counter_nonce(3), sealed, "\8\0\13\194") == nil)
    end },
  { "X25519 public key + shared secret", function()
      local a, b = ("a"):rep(32), ("b"):rep(32)
      check("X25519 agreement", x25519.shared(a, x25519.public_key(b)) ~= nil)
      check("X25519 RFC 7748 6.1", hex(x25519.public_key(unhex(
        "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"))):sub(1, 16) == "8520f0098930a754")
    end },
  { "Ed25519 sign", function()
      check("Ed25519 sign (RFC 8032 test 1)", hex(ed25519.sign(seed, "")):sub(1, 16) == "e5564300c360ac72")
    end },
  { "Ed25519 verify", function()
      local sig = unhex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
      local pub = unhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
      check("Ed25519 verify", ed25519.verify(pub, "", sig) == true)
    end },
  { "SRP client setup (A = g^a)", function()
      srp_client = srp.client("Pair-Setup", srp_v.pin, unhex(srp_v.a))
      check("SRP A matches srptools", srp_client:public_key() == unhex(srp_v.A))
    end },
  { "SRP process (S, K, M1)", function()
      check("SRP M1 matches srptools", srp_client:process(unhex(srp_v.B), unhex(srp_v.salt)) == unhex(srp_v.M1))
      check("SRP M2 verifies", srp_client:verify_server(unhex(srp_v.M2)))
    end },
  { "OPACK decode _hidC", function()
      local msg = opack.decode(unhex(opack_v.packed))
      check("OPACK _hidC", msg._i == "_hidC" and opack.encode(msg) == unhex(opack_v.packed_norefs))
    end },
}

local job_index, co, slices, compute, started = 0, nil, 0, 0, nil

local function finish()
  print("")
  print("| Job | Slices | Compute ms (os.clock) |")
  print("| --- | ---: | ---: |")
  for _, r in ipairs(rows) do print(r) end
  print(string.format("\n%s: %d check(s) failed. Wall time per job: compare the START/END log timestamps.",
    failures == 0 and "DONE" or "PROBLEMS", failures))
end

local step

local function next_job()
  job_index = job_index + 1
  local job = jobs[job_index]
  if not job then return finish() end
  print("START " .. job[1])
  co = coroutine.create(job[2])
  slices, compute = 0, 0
  return step()
end

step = function()
  sched.reset()
  local t0 = clock()
  local ok, err = coroutine.resume(co)
  compute = compute + (clock() - t0)
  slices = slices + 1
  if not ok then
    failures = failures + 1
    print("ERROR " .. tostring(err))
  end
  if not ok or coroutine.status(co) == "dead" then
    print("END   " .. jobs[job_index][1])
    rows[#rows + 1] = string.format("| %s | %d | %.1f |", jobs[job_index][1], slices, compute * 1000)
    if Timer and Timer.CallAfter then return Timer.CallAfter(next_job, 0) end
    return next_job()
  end
  if Timer and Timer.CallAfter then return Timer.CallAfter(step, 0) end
  return step()
end

print(string.format("Apple TV plugin core check v2: %s, slice budget %d instructions", _VERSION, sched.BUDGET))
next_job()
