-- App button slots: which installed app each slot opens, the dropdown
-- choices, pre-filling empty slots, and the saved form. No Q-SYS calls.
--
--   local a = apps.new(count)
--   a:set_list({ {bundle_id, name}, ... })   apps in the Apple TV's order
--   a:prefill() -> changed     fill slots nobody chose (never a saved choice,
--                              never "-"), priority apps first
--   a:choices() -> { "-", label, ... }       labels sorted; a name that two
--                              apps share becomes "Name (bundle id)"
--   a:select(slot, label) -> changed         "-" blanks the slot
--   a:slot(i) -> { id, name, installed }     id nil (never chosen) or "-"
--                                            (blank) or a bundle id
--   a:save() -> text, a:load(text)           lines "NN=<bundle id or ->" with
--                                            "\t<name>" after a known id, so
--                                            names show before the list comes

local M = {}

M.PRIORITY = {
  "com.apple.TVWatchList",   -- TV
  "com.google.ios.youtube",  -- YouTube
  "com.netflix.Netflix",     -- Netflix
  "com.plexapp.plex",        -- Plex
  "com.disney.disneyplus",   -- Disney+
  "com.amazon.aiv.AIVApp",   -- Prime Video
  "com.wbd.stream",          -- HBO Max
  "com.hulu.plus",           -- Hulu
  "com.cbsvideo.app",        -- Paramount+
  "com.peacocktv.peacock",   -- Peacock
  "com.apple.TVMusic",       -- Music
  "com.spotify.client",      -- Spotify
}

local Apps = {}
Apps.__index = Apps

function M.new(count)
  return setmetatable({ count = count, ids = {}, list = nil, names = {}, labels = {}, by_label = {},
    saved_names = {} }, Apps)
end

function Apps:set_list(list)
  self.list = list
  self.names, self.labels, self.by_label = {}, {}, {}
  local seen = {}
  for _, app in ipairs(list) do
    self.names[app[1]] = app[2]
    seen[app[2]] = (seen[app[2]] or 0) + 1
  end
  for _, app in ipairs(list) do
    local label = seen[app[2]] > 1 and (app[2] .. " (" .. app[1] .. ")") or app[2]
    self.labels[app[1]] = label
    self.by_label[label] = app[1]
  end
end

function Apps:choices()
  local out = {}
  for label in pairs(self.by_label) do out[#out + 1] = label end
  table.sort(out, function(x, y)
    local lx, ly = x:lower(), y:lower()
    if lx ~= ly then return lx < ly end
    return x < y
  end)
  table.insert(out, 1, "-")
  return out
end

function Apps:prefill()
  if not self.list then return false end
  local used = {}
  for i = 1, self.count do
    if self.ids[i] then used[self.ids[i]] = true end
  end
  local candidates = {}
  for _, id in ipairs(M.PRIORITY) do
    if self.names[id] and not used[id] then candidates[#candidates + 1] = id; used[id] = true end
  end
  for _, app in ipairs(self.list) do
    if not used[app[1]] then candidates[#candidates + 1] = app[1]; used[app[1]] = true end
  end
  local changed, k = false, 1
  for i = 1, self.count do
    if self.ids[i] == nil and candidates[k] then
      self.ids[i] = candidates[k]
      k = k + 1
      changed = true
    end
  end
  return changed
end

function Apps:select(slot, label)
  if slot < 1 or slot > self.count then return false end
  local id
  if label == "-" or label == "" then
    id = "-"
  else
    id = self.by_label[label]
    if not id then return false end
  end
  if self.ids[slot] == id then return false end
  self.ids[slot] = id
  return true
end

function Apps:slot(i)
  if i < 1 or i > self.count then return nil end
  local id = self.ids[i]
  if id == nil or id == "-" then return { id = id, name = "", installed = false } end
  local name = self.names[id] or self.saved_names[id]
  -- Until the Apple TV's list arrives, a saved app counts as installed.
  local installed = self.list == nil or self.names[id] ~= nil
  return { id = id, name = name or id, label = self.labels[id] or name or id, installed = installed }
end

function Apps:save()
  local lines = {}
  for i = 1, self.count do
    local id = self.ids[i]
    if id then
      local name = id ~= "-" and (self.names[id] or self.saved_names[id])
      lines[#lines + 1] = string.format("%02d=%s%s\n", i, id, name and ("\t" .. name) or "")
    end
  end
  return table.concat(lines)
end

function Apps:load(text)
  for slot, rest in (text or ""):gmatch("(%d+)=([^\r\n]+)") do
    slot = tonumber(slot)
    local id, name = rest:match("^([^\t]+)\t(.+)$")
    id = id or rest
    if slot >= 1 and slot <= self.count and id ~= "" then
      self.ids[slot] = id
      if name then self.saved_names[id] = name end
    end
  end
end

return M
