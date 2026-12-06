local t = require("lib.t")

-- Load the plugin definition the way Designer does (Controls is nil).
local function load_definition()
  ABOUT_LOGO = nil
  dofile("src/plugin/definition.lua")
end

t.test("every control has exactly one place across the pages", function()
  load_definition()
  local placed = {}
  for i, page in ipairs(GetPages({})) do
    local layout, graphics = GetControlLayout({ page_index = { Value = i } })
    t.ok(#graphics > 0, "page " .. page.name .. " has graphics")
    for name in pairs(layout) do
      t.ok(not placed[name], name .. " placed twice")
      placed[name] = page.name
    end
  end
  for _, ctl in ipairs(GetControls({})) do
    t.ok(placed[ctl.Name], "no place for " .. ctl.Name)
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
  local pages = GetPages({})
  t.eq(pages[#pages].name, "About")
  local _, graphics = GetControlLayout({ page_index = { Value = #pages } })
  local found = false
  for _, g in ipairs(graphics) do
    if g.Text == "Version " .. PluginInfo.Version then found = true end
  end
  t.ok(found, "version line")
end)
