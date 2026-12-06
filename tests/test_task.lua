local t = require("lib.t")
local task = require("task")

t.test("seq runs steps in order and passes values along", function()
  local tk = task.seq({ function() return 1 end, function(v) return v + 1 end, function(v) return v * 10 end })
  t.eq(task.sync(tk), 20)
end)

t.test("a step can return a task, whose result becomes the next value", function()
  local tk = task.seq({ function() return task.value(5) end, function(v) return v + 1 end })
  t.eq(task.sync(tk), 6)
end)

t.test("loop stops at the budget and resumes", function()
  local n = 0
  local tk = task.loop(10, function() n = n + 1 end, 30000)
  local used, done = tk:run(task.BUDGET)
  t.eq(n, 3); t.eq(used, 90000); t.eq(done, false)
  repeat used, done = tk:run(task.BUDGET) until done
  t.eq(n, 10)
end)

t.test("an oversized unit runs alone at the start of a callback", function()
  local ran = 0
  local tk = task.loop(2, function() ran = ran + 1 end, 150000)
  tk:run(task.BUDGET); t.eq(ran, 1)
  tk:run(task.BUDGET); t.eq(ran, 2)
end)

t.test("a nested oversized unit waits for a fresh callback", function()
  local log = {}
  local tk = task.seq({
    { function() log[#log + 1] = "small" end, 40000 },
    function()
      return task.loop(1, function() log[#log + 1] = "big" end, 150000)
    end,
  })
  local used, done = tk:run(task.BUDGET)
  t.eq(table.concat(log, ","), "small", "big must not share the callback")
  t.eq(done, false)
  used, done = tk:run(task.BUDGET)
  t.eq(table.concat(log, ","), "small,big")
  t.eq(done, true)
end)

t.test("fits() rules", function()
  t.eq(task.fits(0, 50000, task.BUDGET), true)
  t.eq(task.fits(60000, 50000, task.BUDGET), false)
  t.eq(task.fits(0, 150000, task.BUDGET), true)
  t.eq(task.fits(0, 150000, task.BUDGET - 1), false)
end)
