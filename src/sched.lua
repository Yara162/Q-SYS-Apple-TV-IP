-- Cooperative slicing for the Q-SYS Core's execution cap.
--
-- The Core stops a script that runs more than about 200,000 Lua VM
-- instructions without returning to the event loop ("Max execution limits
-- exceeded"); the count restarts each time a coroutine is resumed from a
-- Timer callback. Long computations therefore run inside a coroutine and
-- call sched.tick(cost) from their hot loops, where cost is the rough number
-- of instructions done since the last tick. Once the running total passes
-- sched.BUDGET, tick yields; the caller resumes the coroutine from a timer.
--
-- Outside a coroutine (or in one that cannot yield) tick does nothing, so the
-- same code runs unchanged on a PC.
--
-- Hot loops must not tick while module-level scratch state is half-updated,
-- and only one long computation may run at a time per Lua state.

local sched = {}

sched.BUDGET = 100000

local used = 0

function sched.tick(cost)
  used = used + cost
  if used >= sched.BUDGET then
    used = 0
    if coroutine.isyieldable() then coroutine.yield() end
  end
end

-- Call when resuming after an outside yield, so the budget starts fresh.
function sched.reset() used = 0 end

return sched
