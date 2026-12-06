local t = require("lib.t")
local apps = require("plugin.apps")

-- Part of the app list an Apple TV 4K on tvOS 27.2.1 returned, in its order.
local LIST = {
  { "tv.twitch", "Twitch" },
  { "com.google.ios.youtube", "YouTube" },
  { "com.netflix.Netflix", "Netflix" },
  { "com.plexapp.plex", "Plex" },
  { "com.apple.TVMusic", "Music" },
  { "com.hulu.plus", "Hulu" },
  { "com.amazon.aiv.AIVApp", "Prime Video" },
  { "com.wbd.stream", "HBO Max" },
  { "com.apple.TVSettings", "Settings" },
  { "com.disney.disneyplus", "Disney+" },
  { "com.apple.TVWatchList", "TV" },
}

local function names(a, n)
  local out = {}
  for i = 1, n do out[i] = a:slot(i).name end
  return table.concat(out, ",")
end

t.test("pre-fill follows the priority list, then the Apple TV's order", function()
  local a = apps.new(10)
  a:set_list(LIST)
  t.eq(a:prefill(), true)
  t.eq(names(a, 10), "TV,YouTube,Netflix,Plex,Disney+,Prime Video,HBO Max,Hulu,Music,Twitch")
end)

t.test("pre-fill never overwrites a saved choice, including a blank one", function()
  local a = apps.new(4)
  a:load("02=com.plexapp.plex\n03=-\n")
  a:set_list(LIST)
  a:prefill()
  t.eq(a:slot(2).name, "Plex")
  t.eq(a:slot(3).id, "-")
  t.eq(a:slot(3).name, "")
  t.eq(a:slot(1).name, "TV")
  t.eq(a:slot(4).name, "YouTube", "Plex is already in slot 2, so slot 4 gets the next one")
end)

t.test("pre-fill before the list arrives does nothing", function()
  local a = apps.new(3)
  t.eq(a:prefill(), false)
  t.eq(a:slot(1).id, nil)
end)

t.test("choices are '-' then names in alphabetical order", function()
  local a = apps.new(2)
  a:set_list(LIST)
  local c = a:choices()
  t.eq(c[1], "-")
  t.eq(c[2], "Disney+")
  t.eq(c[#c], "YouTube")
  t.eq(#c, #LIST + 1)
end)

t.test("duplicate names are told apart by bundle id", function()
  local a = apps.new(2)
  a:set_list({ { "a.one", "Player" }, { "b.two", "Player" } })
  local c = a:choices()
  t.eq(c[2], "Player (a.one)")
  t.eq(c[3], "Player (b.two)")
  t.eq(a:select(1, "Player (b.two)"), true)
  t.eq(a:slot(1).id, "b.two")
  t.eq(a:slot(1).name, "Player")
end)

t.test("select by dropdown string, '-' blanks a slot, unknown strings are ignored", function()
  local a = apps.new(2)
  a:set_list(LIST)
  t.eq(a:select(1, "Netflix"), true)
  t.eq(a:slot(1).id, "com.netflix.Netflix")
  t.eq(a:select(1, "Netflix"), false, "no change")
  t.eq(a:select(1, "-"), true)
  t.eq(a:slot(1).id, "-")
  t.eq(a:select(1, "Not an app"), false)
end)

t.test("a saved app that is no longer installed shows its bundle id", function()
  local a = apps.new(1)
  a:load("01=com.gone.app\n")
  a:set_list(LIST)
  a:prefill()
  t.eq(a:slot(1).id, "com.gone.app")
  t.eq(a:slot(1).name, "com.gone.app")
  t.eq(a:slot(1).installed, false)
end)

t.test("save and load round-trip; slots beyond the count are ignored", function()
  local a = apps.new(3)
  a:set_list(LIST)
  a:prefill()
  a:select(2, "-")
  local text = a:save()
  t.eq(text, "01=com.apple.TVWatchList\tTV\n02=-\n03=com.netflix.Netflix\tNetflix\n")
  local b = apps.new(2)
  b:load(text .. "09=com.x\nnonsense\n")
  t.eq(b:slot(1).id, "com.apple.TVWatchList")
  t.eq(b:slot(2).id, "-")
  t.eq(b:slot(3), nil)
end)

t.test("saved names show before the Apple TV's list arrives, and launch is allowed", function()
  local a = apps.new(2)
  a:load("01=com.plexapp.plex\tPlex\n02=com.old.style\n")
  t.eq(a:slot(1).name, "Plex")
  t.eq(a:slot(1).installed, true)
  t.eq(a:slot(2).name, "com.old.style", "files from 1.1.0 betas without names still load")
end)
