-- Core probe 2: how the Q-SYS execution cap treats coroutines.
-- Paste into a Control Script on the Core and send back the debug output.
--
-- Questions:
--  A. What does debug.gethook() report (a Lua function or a C "external hook"),
--     with which mask and count?
--  B. Does a coroutine's instruction count carry over between resumes from
--     separate timer callbacks? (yield every ~60k instructions; does it die
--     around the 4th slice?)
--  C. Does a coroutine created in a later callback start with a fresh count?
--  D. If the hook is a Lua function: re-applying it to the coroutine before
--     each resume, does the coroutine then get a fresh count per callback?
--  E. How long does Timer.CallAfter(f, 0) take to come back?

local clock = os.clock

local function report(...) print(string.format(...)) end

-- Light loop body: about 13 Lua instructions per iteration (as in probe 1),
-- so 4,600 iterations is about 60,000 instructions.
local SLICE_ITERS = 4600
local sink = 0

local function spin(iters)
  for i = 1, iters do sink = sink + i end
end

-- Run a coroutine that spins SLICE_ITERS then yields, up to max_slices
-- times; before each resume, call before_resume(co) if given. Reports how
-- many slices completed before an error (or all of them). Calls done().
local function slices_test(label, max_slices, before_resume, done)
  local co = coroutine.create(function()
    for _ = 1, max_slices do
      spin(SLICE_ITERS)
      coroutine.yield()
    end
  end)
  local completed = 0
  local function step()
    if before_resume then before_resume(co) end
    local ok, err = coroutine.resume(co)
    if not ok then
      report("%s: died after %d full slices of ~60k instructions: %s", label, completed, tostring(err))
      return done()
    end
    if coroutine.status(co) == "dead" then
      report("%s: all %d slices completed (~%dk instructions in total)", label, completed, completed * 60)
      return done()
    end
    completed = completed + 1
    Timer.CallAfter(step, 0)
  end
  step()
end

local tests = {}

tests[#tests + 1] = function(done)
  local h, mask, count = debug.gethook()
  report("A. Main thread debug.gethook(): hook type=%s value=%s mask=%q count=%s",
    type(h), tostring(h), tostring(mask), tostring(count))
  local co = coroutine.create(function()
    local h2, mask2, count2 = debug.gethook()
    report("A. Inside a coroutine debug.gethook(): hook type=%s value=%s mask=%q count=%s",
      type(h2), tostring(h2), tostring(mask2), tostring(count2))
  end)
  coroutine.resume(co)
  done()
end

tests[#tests + 1] = function(done)
  slices_test("B. One coroutine, plain resumes", 10, nil, done)
end

tests[#tests + 1] = function(done)
  slices_test("C. A new coroutine in a later callback", 2, nil, done)
end

tests[#tests + 1] = function(done)
  local h, mask, count = debug.gethook()
  if type(h) ~= "function" then
    report("D. Skipped: the main thread's hook is not a Lua function (%s)", tostring(h))
    return done()
  end
  slices_test("D. One coroutine, Q-SYS hook re-applied before each resume", 10,
    function(co) debug.sethook(co, h, mask, count) end, done)
end

tests[#tests + 1] = function(done)
  local hops, start = 0, clock()
  report("E. CallAfter(0) latency: START 100 hops (compare log timestamps)")
  local function hop()
    hops = hops + 1
    if hops < 100 then return Timer.CallAfter(hop, 0) end
    report("E. CallAfter(0) latency: END 100 hops, os.clock advanced %.1f ms", (clock() - start) * 1000)
    done()
  end
  Timer.CallAfter(hop, 0)
end

local i = 0
local function next_test()
  i = i + 1
  if i > #tests then return print("Core probe 2: done") end
  local ok, err = pcall(tests[i], function() Timer.CallAfter(next_test, 0.2) end)
  if not ok then
    report("Test %d raised: %s", i, tostring(err))
    Timer.CallAfter(next_test, 0.2)
  end
end

print("Core probe 2: starting")
next_test()
