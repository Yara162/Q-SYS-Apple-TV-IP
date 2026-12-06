-- Resumable tasks for the Q-SYS Core's execution cap.
--
-- The Core stops a script after about 200,000 Lua VM instructions in one
-- timer callback ("Max execution limits exceeded"). The count is kept per
-- Lua thread and set from C, so a long-lived coroutine keeps accumulating
-- across resumes and dies too. Long computations are therefore written as
-- tasks: objects that keep their own state and do a bounded amount of work
-- per call. A driver calls task:run(budget) from successive timer callbacks.
--
-- Costs are Lua VM instructions, measured with a count hook on a PC (the Core
-- runs the same Lua 5.3 bytecode).
--
--   t:run(budget) -> used, done     run units until the next would exceed
--                                   budget (at least one unit when called
--                                   with the full task.BUDGET)
--   t.result                        the value, once done
--
--   task.loop(n, body, cost)        body(i) for i = 1..n, each costing cost
--   task.seq(steps)                 run steps in order. A step is a function
--                                   (or {function, cost}) called with the
--                                   previous step's value; it returns a value
--                                   or a task, which is run before moving on.
--   task.value(v)                   a finished task holding v
--   task.new(run)                   a custom task from run(self, budget)
--   task.is_task(x)
--   task.sync(t)                    run to completion now; returns t.result
--   task.drive(t, on_done, budget)  on the Core: run over Timer.CallAfter

local task = {}

task.BUDGET = 100000

-- Default cost of a plain function step in task.seq.
local STEP_COST = 1000

local TaskMT = {}
TaskMT.__index = TaskMT

function task.is_task(x)
  return getmetatable(x) == TaskMT
end

local function new(run)
  return setmetatable({ run = run }, TaskMT)
end

-- A custom task: run(self, budget) -> used, done; set self.result when done.
task.new = new

-- May a unit costing cost run, with used spent of budget? Always when it
-- fits. A unit too big to fit still runs when nothing has been spent in this
-- timer callback (budget is the full task.BUDGET and used is 0), so every
-- task makes progress; never when an enclosing task has already spent part
-- of the callback, or the callback could run past the Core's cap.
function task.fits(used, cost, budget)
  return used + cost <= budget or (used == 0 and budget >= task.BUDGET)
end

function task.value(v)
  local t = new(function() return 0, true end)
  t.result = v
  return t
end

function task.loop(n, body, cost)
  local i = 1
  return new(function(_, budget)
    local used = 0
    while i <= n do
      if not task.fits(used, cost, budget) then return used, false end
      body(i)
      used = used + cost
      i = i + 1
    end
    return used, true
  end)
end

function task.seq(steps)
  local i, current, value = 1, nil, nil
  local t
  t = new(function(_, budget)
    local used = 0
    while i <= #steps do
      if current then
        local u, done = current:run(budget - used)
        used = used + u
        if not done then return used, false end
        value = current.result
        current = nil
        i = i + 1
      else
        local step, cost = steps[i], STEP_COST
        if type(step) == "table" then step, cost = step[1], step[2] end
        if not task.fits(used, cost, budget) then return used, false end
        local r = step(value)
        used = used + cost
        if task.is_task(r) then
          current = r
        else
          value = r
          i = i + 1
        end
      end
    end
    t.result = value
    return used, true
  end)
  return t
end

function task.sync(t)
  local done
  repeat
    local _
    _, done = t:run(math.maxinteger)
  until done
  return t.result
end

-- Run t on the Q-SYS Core, one budget per timer callback; then on_done(result).
-- on_error(message) is called if a step raises an error.
function task.drive(t, on_done, budget, on_error)
  budget = budget or task.BUDGET
  local function step()
    local ok, used_or_err, done = pcall(t.run, t, budget)
    if not ok then
      if on_error then return on_error(used_or_err) end
      error(used_or_err)
    end
    if done then return on_done(t.result) end
    Timer.CallAfter(step, 0)
  end
  Timer.CallAfter(step, 0)
end

return task
