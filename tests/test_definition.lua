local t = require("lib.t")

-- Load the plugin definition the way Designer does (Controls is nil).
local function load_definition()
  ABOUT_LOGO = nil
  dofile("src/plugin/definition.lua")
end

local function props(apps, page, np)
  return { ["App Buttons"] = { Value = apps }, page_index = page and { Value = page } or nil,
    ["Now Playing"] = { Value = np == true } }
end

t.test("every control has exactly one place across the pages", function()
  load_definition()
  local placed = {}
  for i, page in ipairs(GetPages(props(8))) do
    local layout, graphics = GetControlLayout(props(8, i))
    t.ok(#graphics > 0, "page " .. page.name .. " has graphics")
    for name in pairs(layout) do
      t.ok(not placed[name], name .. " placed twice")
      placed[name] = page.name
    end
  end
  for _, ctl in ipairs(GetControls(props(8))) do
    -- App name outputs are pins only (the launch button shows the name).
    if not ctl.Name:match("^App%d%dName$") then t.ok(placed[ctl.Name], "no place for " .. ctl.Name) end
  end
end)

t.test("pages are Setup, Remote, Keyboard, Apps, About; no Apps page with 0 app buttons", function()
  load_definition()
  local function names(n)
    local out = {}
    for _, p in ipairs(GetPages(props(n))) do out[#out + 1] = p.name end
    return table.concat(out, ",")
  end
  t.eq(names(8), "Setup,Remote,Keyboard,Apps,About")
  t.eq(names(0), "Setup,Remote,Keyboard,About")
end)

t.test("App Buttons decides how many slots exist", function()
  load_definition()
  local function has(n, name)
    for _, c in ipairs(GetControls(props(n))) do if c.Name == name then return true end end
    return false
  end
  t.ok(has(10, "App10Launch") and has(10, "App10Select") and has(10, "App10Name"))
  t.ok(has(3, "App03Launch") and not has(3, "App04Launch"))
  t.ok(not has(0, "RefreshApps") and not has(0, "App01Launch"))
  t.ok(has(0, "VolumeUp") and has(0, "Next"))
end)

t.test("existing v1.0 control names are kept", function()
  load_definition()
  local names = {}
  for _, c in ipairs(GetControls(props(8))) do names[c.Name] = true end
  for _, n in ipairs({ "Status", "Connected", "DeviceName", "IPAddress", "Pair", "PIN", "Unpair", "Credentials",
    "Up", "Down", "Left", "Right", "Select", "Menu", "Home", "PlayPause" }) do
    t.ok(names[n], n)
  end
end)

t.test("plugin info follows the SmartSpaces conventions", function()
  load_definition()
  t.eq(PluginInfo.Id, "smartspaces.appletv-ip")
  t.ok(PluginInfo.Name:find("^Smart Spaces WI~"), PluginInfo.Name)
  t.ok(PluginInfo.Version:match("^%d+%.%d+%.%d+$"), PluginInfo.Version)
end)

t.test("the About page is last and shows the version", function()
  load_definition()
  local pages = GetPages(props(8))
  t.eq(pages[#pages].name, "About")
  local _, graphics = GetControlLayout(props(8, #pages))
  local found = false
  for _, g in ipairs(graphics) do
    if g.Text == "Version " .. PluginInfo.Version then found = true end
  end
  t.ok(found, "version line")
end)

t.test("App Buttons goes up to 50, and 50 rows each have one place", function()
  load_definition()
  local max
  for _, p in ipairs(GetProperties()) do if p.Name == "App Buttons" then max = p.Max end end
  t.eq(max, 50)
  local placed, count = {}, 0
  for i in ipairs(GetPages(props(50))) do
    local layout = GetControlLayout(props(50, i))
    for name in pairs(layout) do t.ok(not placed[name], name); placed[name] = true end
  end
  for _, c in ipairs(GetControls(props(50))) do
    if not c.Name:match("^App%d%dName$") then t.ok(placed[c.Name], "no place for " .. c.Name) end
    count = count + 1
  end
  t.ok(placed["App50Launch"], "App50Launch")
end)

t.test("every key the controller handles exists as a control", function()
  load_definition()
  local names = {}
  for _, c in ipairs(GetControls(props(8))) do names[c.Name] = true end
  local controller = require("plugin.controller")
  for name in pairs(controller.KEYS) do t.ok(names[name], name) end
  for name in pairs(controller.FLAGS) do t.ok(names[name], name) end
  for _, n in ipairs({ "KeyShift", "KeyBackspace", "KeyClear", "KeyboardEntry", "KeyboardText", "KeyboardActive",
    "SkipBack", "SkipForward", "Rewind", "FastForward" }) do
    t.ok(names[n], n)
  end
end)

t.test("every control and graphic stays inside its page's background", function()
  load_definition()
  for _, n in ipairs({ 0, 8, 50, -8 }) do
    local np = n < 0
    n = math.abs(n)
    for i, page in ipairs(GetPages(props(n, nil, np))) do
      local layout, graphics = GetControlLayout(props(n, i, np))
      local bw, bh = graphics[1].Size[1], graphics[1].Size[2]
      local function inside(what, pos, size)
        t.ok(pos[1] >= 0 and pos[2] >= 0 and pos[1] + size[1] <= bw and pos[2] + size[2] <= bh,
          string.format("%s on %s (%d apps) at %d,%d size %dx%d, background %dx%d",
            what, page.name, n, pos[1], pos[2], size[1], size[2], bw, bh))
      end
      for name, e in pairs(layout) do inside(name, e.Position, e.Size) end
      for j = 2, #graphics do
        local g = graphics[j]
        if g.Position and g.Size then inside(g.Text or g.Type, g.Position, g.Size) end
      end
    end
  end
end)

t.test("Now Playing property adds the page, its controls, and the AirPlay setup row", function()
  load_definition()
  local np_prop
  for _, p in ipairs(GetProperties()) do if p.Name == "Now Playing" then np_prop = p end end
  t.eq(np_prop.Type, "boolean"); t.eq(np_prop.Value, false)
  local function names(np)
    local out = {}
    for _, p in ipairs(GetPages(props(8, nil, np))) do out[#out + 1] = p.name end
    return table.concat(out, ",")
  end
  t.eq(names(true), "Setup,Remote,Now Playing,Keyboard,Apps,About")
  t.eq(names(false), "Setup,Remote,Keyboard,Apps,About")
  local placed = {}
  for i in ipairs(GetPages(props(8, nil, true))) do
    for name in pairs((GetControlLayout(props(8, i, true)))) do
      t.ok(not placed[name], name .. " placed twice")
      placed[name] = true
    end
  end
  local nowplaying = require("plugin.nowplaying")
  local ctls = {}
  for _, c in ipairs(GetControls(props(8, nil, true))) do
    ctls[c.Name] = c
    if not c.Name:match("^App%d%dName$") then t.ok(placed[c.Name], "no place for " .. c.Name) end
  end
  for _, n in ipairs(nowplaying.TEXT_OUTPUTS) do t.ok(ctls[n], n) end
  for _, n in ipairs(nowplaying.BUTTONS) do t.ok(ctls[n], n) end
  for _, n in ipairs({ "NPStatus", "NPProgress", "AirPlayCredentials", "NowPlayingConnected" }) do t.ok(ctls[n], n) end
  t.eq(ctls.NPProgress.Max, 1000)
  for _, c in ipairs(GetControls(props(8, nil, false))) do t.ok(not c.Name:find("^NP"), c.Name) end
end)
