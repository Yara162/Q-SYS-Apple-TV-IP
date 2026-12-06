-- Run a Q-SYS script under a simulation of the Core's execution cap.
--
--   lua5.3 tools/sim_core.lua dist/core-check.lua
--
-- Models what probes 1 and 2 and the v2 Core check showed on a Core Nano:
--  * a C count hook stops a Lua thread after 200,000 VM instructions;
--  * the main thread starts each timer callback with a fresh count;
--  * a coroutine inherits the hook when created, and its count is never
--    restarted between resumes.
-- Timer.CallAfter callbacks run back to back, in order.

local path = assert(arg[1], "usage: lua5.3 tools/sim_core.lua SCRIPT")
local CAP = 200000

local queue = {}
Timer = { CallAfter = function(fn) queue[#queue + 1] = fn end }

local function arm(thread)
  local n = 0
  local function hook()
    n = n + 1000
    if n >= CAP then error("Max execution limits exceeded (simulated)") end
  end
  if thread then debug.sethook(thread, hook, "", 1000) else debug.sethook(hook, "", 1000) end
end

local real_create = coroutine.create
coroutine.create = function(fn)
  local co = real_create(fn)
  arm(co)
  return co
end

local function callback(fn)
  arm()
  local ok, err = pcall(fn)
  debug.sethook()
  if not ok then print("CALLBACK DIED: " .. tostring(err)) end
end

callback(function() dofile(path) end)
local n = 1
while #queue > 0 do
  callback(table.remove(queue, 1))
  n = n + 1
end
print(string.format("[sim_core] %d callbacks", n))
