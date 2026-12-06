-- Serial task worker: runs tasks (see task.lua) one at a time, in the order
-- submitted, at most one task.BUDGET per timer callback, so the Q-SYS Core's
-- per-callback instruction cap is never reached. Everything heavy in the
-- plugin goes through one worker, which also keeps encrypted frames in order.
--
--   local w = worker.new(schedule)   schedule(fn): call fn on a later timer
--                                    callback (Timer.CallAfter(fn, 0))
--   w:submit(task, on_done, on_error)   on_done(result); on_error(message)
--   w:clear()                        drop running and queued tasks; their
--                                    callbacks never fire
--   w:busy() -> boolean

local task = require("task")

local M = {}

local Worker = {}
Worker.__index = Worker

function M.new(schedule)
  return setmetatable({ schedule = schedule, queue = {}, generation = 0, scheduled = false }, Worker)
end

function Worker:busy()
  return #self.queue > 0
end

function Worker:submit(t, on_done, on_error)
  self.queue[#self.queue + 1] = { task = t, on_done = on_done, on_error = on_error }
  self:kick()
end

function Worker:clear()
  self.queue = {}
  self.generation = self.generation + 1
end

function Worker:kick()
  if self.scheduled or #self.queue == 0 then return end
  self.scheduled = true
  local generation = self.generation
  self.schedule(function()
    self.scheduled = false
    if generation ~= self.generation then return self:kick() end
    self:step()
  end)
end

-- One timer callback: one budget for the task at the head of the queue.
function Worker:step()
  local job = self.queue[1]
  if not job then return end
  local generation = self.generation
  local ok, used_or_err, done = pcall(function() return job.task:run(task.BUDGET) end)
  if generation ~= self.generation then return self:kick() end
  if not ok or done then
    table.remove(self.queue, 1)
    if not ok then
      if job.on_error then job.on_error(used_or_err) end
    elseif job.on_done then
      job.on_done(job.task.result)
    end
  end
  self:kick()
end

return M
