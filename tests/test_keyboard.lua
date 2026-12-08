local t = require("lib.t")
local keyboard = require("companion.keyboard")
local bplist = require("codec.bplist")
local opack = require("codec.opack")

local SESSION = ("\7"):rep(16)

-- An Apple-style input archive with the given current text.
local function archive(text)
  return bplist.encode(bplist.dict({
    { "$version", 100000 }, { "$archiver", "RTIKeyedArchiver" },
    { "$top", bplist.dict({ { "sessionUUID", bplist.uid(1) }, { "documentState", bplist.uid(2) } }) },
    { "$objects", bplist.array({ "$null", bplist.data(SESSION),
      bplist.dict({ { "docSt", bplist.uid(3) } }),
      bplist.dict({ { "contextBeforeInput", bplist.uid(4) } }), text }) },
  }))
end

-- A fake session: answers _tiStop/_tiStart at once and applies _tiC events
-- to its own text, the way the Apple TV's field would change.
local function fake_session(focused, text)
  local s = { text = text, requests = {}, events = 0 }
  function s:request(name, _, cb)
    self.requests[#self.requests + 1] = name
    if name == "_tiStart" then
      local c = opack.dict()
      if focused then c._tiD = opack.bytes(archive(self.text)) end
      local m = opack.dict(); m._c = c
      cb(m)
    else
      cb(opack.dict())
    end
  end
  function s:event(name, content)
    assert(name == "_tiC")
    self.events = self.events + 1
    local a = bplist.decode(content._tiD.data)
    local ops = bplist.archive_get(a, { "textOperations" })
    if ops.textToAssert then self.text = "" end
    local ins = bplist.archive_get(a, { "textOperations", "keyboardOutput", "insertionText" })
    if ins then self.text = self.text .. ins end
  end
  return s
end

local function run(s, op, arg)
  local result, err
  keyboard.run(s, op, arg, function(t2, e) result, err = t2, e end)
  return result, err
end

t.test("append adds to the field's current text", function()
  local s = fake_session(true, "Pl")
  t.eq(run(s, "append", "ex"), "Plex")
  t.eq(s.text, "Plex")
  t.eq(table.concat(s.requests, ","), "_tiStop,_tiStart")
end)

t.test("set replaces, clear empties, backspace drops one character", function()
  local s = fake_session(true, "old")
  t.eq(run(s, "set", "café"), "café"); t.eq(s.text, "café")
  t.eq(run(s, "backspace"), "caf"); t.eq(s.text, "caf")
  t.eq(run(s, "clear"), ""); t.eq(s.text, "")
end)

t.test("no text field: nothing is sent", function()
  local s = fake_session(false, "")
  local result, err = run(s, "append", "x")
  t.eq(result, nil); t.eq(err, "no text field"); t.eq(s.events, 0)
end)
