-- Minimal assertion helpers for the test runner.
local t = {}

local passed, failed, current_file = 0, 0, "?"
t.slow = os.getenv("SLOW") == "1"

function t.hex(s)
  return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

function t.unhex(h)
  h = h:gsub("%s", "")
  assert(#h % 2 == 0, "odd-length hex")
  return (h:gsub("..", function(b) return string.char(tonumber(b, 16)) end))
end

local function show(v)
  if type(v) == "string" then return "hex:" .. t.hex(v) end
  return tostring(v)
end

-- Raise an error if actual ~= expected (strings compared byte-exact).
function t.eq(actual, expected, label)
  if actual ~= expected then
    error(string.format("%s\n    expected %s\n    actual   %s",
      label or "values differ", show(expected), show(actual)), 2)
  end
end

function t.ok(cond, label)
  if not cond then error(label or "expected true", 2) end
end

function t.test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print("ok    " .. current_file .. " :: " .. name)
  else
    failed = failed + 1
    print("FAIL  " .. current_file .. " :: " .. name .. "\n    " .. tostring(err))
  end
end

-- Like t.test, but skipped unless SLOW=1.
function t.slow_test(name, fn)
  if t.slow then return t.test(name, fn) end
  print("skip  " .. current_file .. " :: " .. name .. " (set SLOW=1)")
end

-- Simulated Q-SYS execution cap. Runs a task the way the plugin will on the
-- Core: one task:run(task.BUDGET) per "timer callback", each with a fresh
-- instruction count, failing with "Max execution limits exceeded" if one
-- callback runs CAP instructions (counted in steps of 1,000). Returns the
-- task's result, the number of callbacks and the largest one.
t.CAP = 200000

function t.capped(tk)
  local task = require("task")
  assert(task.is_task(tk), "t.capped expects a task")
  local callbacks, largest, count = 0, 0, 0
  local function hook()
    count = count + 1000
    if count >= t.CAP then error("Max execution limits exceeded (simulated)") end
  end
  while true do
    count = 0
    debug.sethook(hook, "", 1000)
    local ok, used_or_err, done = pcall(function() return tk:run(task.BUDGET) end)
    debug.sethook() -- always off again, even after an error
    callbacks = callbacks + 1
    if count > largest then largest = count end
    if not ok then error(used_or_err, 2) end
    if done then return tk.result, callbacks, largest end
  end
end

function t.begin_file(f) current_file = f:match("([^/]+)%.lua$") or f end

function t.file_error(f, err)
  failed = failed + 1
  print("FAIL  " .. f .. " (load error)\n    " .. tostring(err))
end

function t.summary() return passed, failed end

return t
