-- Core check v3: runs each primitive against a known answer, the way the
-- plugin will run it on the Q-SYS Core: as a task (see src/task.lua) that
-- does at most task.BUDGET instructions per timer callback, driven by
-- Timer.CallAfter(f, 0). No coroutines: the Core's instruction count is per
-- Lua thread and does not restart for a long-lived coroutine.
--
-- Built into dist/core-check.lua by tools/build_core_check.sh. Paste that
-- file into a Control Script on the Core and send back the debug output.
-- The Core's log timestamps give wall-clock time per job; the table gives
-- callbacks and compute time (os.clock while running).
-- Also runs under plain Lua 5.3 (no Timer: callbacks run back to back).

local task = require("task")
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

local ed_sig = unhex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")
local ed_pub = unhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
local big_plain = ("x"):rep(3506)
local big_sealed

-- Each job: name, make() -> task, check(result).
local jobs = {
  { "SHA-512 and HMAC (native: " .. tostring(sha512.native) .. ")",
    function() return task.value(true) end,
    function()
      check("SHA-512", hex(sha512.digest("abc")):sub(1, 16) == "ddaf35a193617aba")
      check("HMAC-SHA-512", hex(sha512.hmac("Jefe", "what do ya want for nothing?")):sub(1, 16) == "164b7a7bfcf819e2")
    end },
  { "HKDF session key",
    function() return task.value(hkdf.key("", "ClientEncrypt-main", key)) end,
    function(k) check("HKDF", #k == 32) end },
  { "AEAD seal, 64 B (key press frame)",
    function() return aead.seal_task(key, aead.counter_nonce(1), ("p"):rep(64), "\8\0\0\80") end,
    function(sealed) check("AEAD 64 B", aead.open(key, aead.counter_nonce(1), sealed, "\8\0\0\80") == ("p"):rep(64)) end },
  { "AEAD seal, 3.5 KB (app list frame)",
    function() return aead.seal_task(key, aead.counter_nonce(2), big_plain, "\8\0\13\194") end,
    function(sealed) big_sealed = sealed; check("AEAD seal 3.5 KB", #sealed == 3506 + 16) end },
  { "AEAD open, 3.5 KB (app list frame)",
    function() return aead.open_task(key, aead.counter_nonce(2), big_sealed, "\8\0\13\194") end,
    function(plain) check("AEAD open 3.5 KB", plain == big_plain) end },
  { "X25519 public key",
    function() return x25519.public_key_task(unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")) end,
    function(pub) check("X25519 RFC 7748 6.1", hex(pub):sub(1, 16) == "8520f0098930a754") end },
  { "X25519 shared secret",
    function()
      return x25519.shared_task(unhex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a"),
        unhex("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
    end,
    function(sh) check("X25519 RFC 7748 6.1 shared secret", hex(sh):sub(1, 16) == "4a5d9d5ba4ce2de1") end },
  { "Ed25519 sign",
    function() return ed25519.sign_task(seed, "") end,
    function(sig) check("Ed25519 sign (RFC 8032 test 1)", sig == ed_sig) end },
  { "Ed25519 verify",
    function() return ed25519.verify_task(ed_pub, "", ed_sig) end,
    function(ok) check("Ed25519 verify", ok == true) end },
  { "SRP client setup (A = g^a)",
    function() return srp.client_task("Pair-Setup", srp_v.pin, unhex(srp_v.a)) end,
    function(c) srp_client = c; check("SRP A matches srptools", c:public_key() == unhex(srp_v.A)) end },
  { "SRP process (S, K, M1)",
    function() return srp_client:process_task(unhex(srp_v.B), unhex(srp_v.salt)) end,
    function(m1)
      check("SRP M1 matches srptools", m1 == unhex(srp_v.M1))
      check("SRP M2 verifies", srp_client:verify_server(unhex(srp_v.M2)))
    end },
  { "OPACK decode _hidC",
    function() return task.value(opack.decode(unhex(opack_v.packed))) end,
    function(msg) check("OPACK _hidC", msg._i == "_hidC" and opack.encode(msg) == unhex(opack_v.packed_norefs)) end },
}

local job_index, current, callbacks, compute = 0, nil, 0, 0

local function finish()
  print("")
  print("| Job | Timer callbacks | Compute ms (os.clock) |")
  print("| --- | ---: | ---: |")
  for _, r in ipairs(rows) do print(r) end
  print(string.format("\n%s: %d check(s) failed. Wall time per job: compare the START/END log timestamps.",
    failures == 0 and "DONE" or "PROBLEMS", failures))
end

local function later(fn)
  if Timer and Timer.CallAfter then return Timer.CallAfter(fn, 0) end
  return fn()
end

local step

local function next_job()
  job_index = job_index + 1
  local job = jobs[job_index]
  if not job then return finish() end
  print("START " .. job[1])
  callbacks, compute = 0, 0
  local ok, t = pcall(job[2])
  if not ok then
    failures = failures + 1
    print("ERROR " .. tostring(t))
    print("END   " .. job[1])
    return later(next_job)
  end
  current = t
  return later(step)
end

-- One timer callback: run the current task for one budget.
step = function()
  local job = jobs[job_index]
  local t0 = clock()
  local ok, used_or_err, done = pcall(function() return current:run(task.BUDGET) end)
  compute = compute + (clock() - t0)
  callbacks = callbacks + 1
  if not ok then
    failures = failures + 1
    print("ERROR " .. tostring(used_or_err))
  elseif done then
    local ok2, err = pcall(job[3], current.result)
    if not ok2 then failures = failures + 1; print("ERROR " .. tostring(err)) end
  end
  if not ok or done then
    print("END   " .. job[1])
    rows[#rows + 1] = string.format("| %s | %d | %.1f |", job[1], callbacks, compute * 1000)
    return later(next_job)
  end
  return later(step)
end

print(string.format("Apple TV plugin core check v3: %s, %d instructions per callback", _VERSION, task.BUDGET))
next_job()
