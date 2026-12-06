local t = require("lib.t")
local task = require("task")
local worker = require("runtime.worker")

-- A fake timer: schedule() queues; run() drains one callback at a time.
local function fake_timer()
  local q = {}
  local timer = {}
  function timer.schedule(fn) q[#q + 1] = fn end
  function timer.run(max)
    local n = 0
    while #q > 0 and n < (max or 100000) do
      table.remove(q, 1)()
      n = n + 1
    end
    return n
  end
  return timer
end

local function counting_task(n, log, name)
  return task.loop(n, function(i) log[#log + 1] = name .. i end, 60000)
end

t.test("tasks finish in submission order", function()
  local timer, log, done = fake_timer(), {}, {}
  local w = worker.new(timer.schedule)
  w:submit(counting_task(2, log, "a"), function() done[#done + 1] = "a" end)
  w:submit(counting_task(1, log, "b"), function() done[#done + 1] = "b" end)
  w:submit(task.value(42), function(r) done[#done + 1] = "c" .. r end)
  t.eq(w:busy(), true)
  timer.run()
  t.eq(table.concat(log, ","), "a1,a2,b1")
  t.eq(table.concat(done, ","), "a,b,c42")
  t.eq(w:busy(), false)
end)

t.test("each timer callback runs at most one budget", function()
  local timer, log = fake_timer(), {}
  local w = worker.new(timer.schedule)
  w:submit(counting_task(4, log, "x"))
  t.eq(timer.run(1), 1); t.eq(#log, 1)
  timer.run(1); t.eq(#log, 2)
end)

t.test("a failing task calls on_error and the queue continues", function()
  local timer, events = fake_timer(), {}
  local w = worker.new(timer.schedule)
  w:submit(task.seq({ function() error("boom") end }), function() events[#events + 1] = "done" end,
    function(err) events[#events + 1] = "error:" .. tostring(err):match("boom") end)
  w:submit(task.value(1), function() events[#events + 1] = "next" end)
  timer.run()
  t.eq(table.concat(events, ","), "error:boom,next")
end)

t.test("clear drops running and queued tasks without callbacks", function()
  local timer, log, called = fake_timer(), {}, false
  local w = worker.new(timer.schedule)
  w:submit(counting_task(5, log, "a"), function() called = true end)
  w:submit(counting_task(5, log, "b"), function() called = true end)
  timer.run(1)
  w:clear()
  timer.run()
  t.eq(#log, 1); t.eq(called, false); t.eq(w:busy(), false)
  -- The worker still works afterwards.
  w:submit(task.value(7), function(r) log[#log + 1] = "after" .. r end)
  timer.run()
  t.eq(log[#log], "after7")
end)
