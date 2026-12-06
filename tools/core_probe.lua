-- Core probe: measures the Q-SYS "Max execution limits exceeded" cap.
-- Paste into a Control Script on the Core and send back the debug output.
--
-- Each test runs a loop until the Core stops it, then reports how many
-- iterations and how much time it got. Comparing a light loop with a heavy
-- one tells whether the cap counts time or Lua instructions; running tests
-- in separate timer callbacks tells whether the cap resets between them.

local clock = os.clock
local results = {}

local function report(...)
  local line = string.format(...)
  results[#results + 1] = line
  print(line)
end

-- Runs body(n) in a loop until an error stops it, or 2 seconds pass with no
-- cap (so the probe cannot spin forever). Returns iterations, ms, outcome.
local function until_stopped(body)
  local n, start = 0, clock()
  local ok, err = pcall(function()
    while true do
      n = n + 1
      body(n)
      if n % 1000 == 0 and clock() - start > 2 then return end
    end
  end)
  return n, (clock() - start) * 1000, ok and "no cap within 2 s" or tostring(err)
end

local sink = 0
local light = function(n) sink = sink + n end
local heavy = function(n)
  local t = {}
  for i = 1, 20 do t[i] = (n * i) & 0xffffff end
  sink = sink + t[20]
end

local tests = {
  function()
    report("Environment: %s, debug library: %s, debug.sethook: %s, os.clock: %s",
      _VERSION, tostring(debug ~= nil), tostring(debug and debug.sethook ~= nil),
      tostring(os.clock ~= nil))
    local c0, spins = clock(), 0
    repeat spins = spins + 1 until clock() ~= c0 or spins > 1e6
    report("os.clock step: %.3f ms after %d spins", (clock() - c0) * 1000, spins)
  end,
  function()
    local n, ms, err = until_stopped(light)
    report("Light loop: %d iterations, %.1f ms, stopped by: %s", n, ms, err)
  end,
  function()
    local n, ms, err = until_stopped(heavy)
    report("Heavy loop: %d iterations, %.1f ms, stopped by: %s", n, ms, err)
  end,
  function()
    -- Same light loop again in a later callback: does the cap reset?
    local n, ms, err = until_stopped(light)
    report("Light loop again (later callback): %d iterations, %.1f ms, stopped by: %s", n, ms, err)
  end,
  function()
    -- Inside a coroutine: does yielding reset the cap?
    local co = coroutine.create(function()
      local total = 0
      for slice = 1, 3 do
        local n, ms, err = until_stopped(light)
        total = total + n
        report("Coroutine slice %d: %d iterations, %.1f ms, stopped by: %s", slice, n, ms, err)
        coroutine.yield()
      end
      return total
    end)
    local function step()
      local ok, err = coroutine.resume(co)
      if not ok then report("Coroutine error: %s", tostring(err)) return end
      if coroutine.status(co) ~= "dead" then
        Timer.CallAfter(step, 0.01)
      else
        print("Core probe: done")
      end
    end
    step()
  end,
}

local i = 0
local function next_test()
  i = i + 1
  if i > #tests then return end
  local ok, err = pcall(tests[i])
  if not ok then report("Test %d raised: %s", i, tostring(err)) end
  Timer.CallAfter(next_test, i == #tests and 0 or 0.5)
end

print("Core probe: starting")
next_test()
