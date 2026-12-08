local t = require("lib.t")
local bplist = require("codec.bplist")
local keyboard = require("companion.keyboard")
local vectors = dofile("tests/vectors/bplist.lua")
local H = t.unhex

for i, v in ipairs(vectors) do
  if v.kind == "clear" then
    t.test("pyatv clear payload is byte-identical", function()
      t.eq(keyboard.clear_payload(H(v.session)), H(v.packed))
    end)
  elseif v.kind == "insert" then
    t.test("pyatv insert payload is byte-identical: " .. v.text_lua, function()
      t.eq(keyboard.insert_payload(H(v.session), v.text_lua), H(v.packed))
    end)
    t.test("insert payload decodes to the text: " .. v.text_lua, function()
      local a = bplist.decode(H(v.packed))
      t.eq(bplist.archive_get(a, { "textOperations", "keyboardOutput", "insertionText" }), v.text_lua)
      t.eq(bplist.archive_get(a, { "textOperations", "targetSessionUUID", "NS.uuidbytes" }).data, H(v.session))
    end)
  elseif v.kind == "archive" then
    t.test("an Apple-style input archive gives the session and current text", function()
      local uuid, text = keyboard.read_state(H(v.packed))
      t.eq(uuid, H(v.session))
      t.eq(text, v.text_lua)
    end)
  elseif v.kind == "misc" then
    t.test("plistlib values of every size decode, and re-encode byte-identically", function()
      local x = bplist.decode(H(v.packed))
      t.eq(x.a[1], 0); t.eq(x.a[2], 255); t.eq(x.a[3], 256); t.eq(x.a[4], 65536)
      t.eq(x.a[5], 4294967296); t.eq(x.a[6], -1); t.eq(x.a[7], 1.5)
      t.eq(x.a[8], true); t.eq(x.a[9], false)
      t.eq(x.b.k19, 19); t.eq(x.c.data, ("x"):rep(20)); t.eq(x.d, ("y"):rep(300))
      local b = {}
      for k = 0, 19 do b[#b + 1] = { "k" .. k, k } end
      local again = bplist.encode(bplist.dict({
        { "a", bplist.array({ 0, 255, 256, 65536, 4294967296, -1, 1.5, true, false }) },
        { "b", bplist.dict(b) },
        { "c", bplist.data(("x"):rep(20)) },
        { "d", ("y"):rep(300) },
      }))
      t.eq(again, H(v.packed))
    end)
  end
end

t.test("decode rejects garbage, truncation and bad offsets", function()
  t.eq(bplist.decode("not a plist"), nil)
  local packed = H(vectors[1].packed)
  t.eq(bplist.decode(packed:sub(1, #packed - 40)), nil)
  local bad = packed:sub(1, #packed - 8) .. string.pack(">I8", #packed + 100)
  t.eq(bplist.decode(bad), nil)
end)

t.test("backspace removes one whole UTF-8 character", function()
  t.eq(keyboard.drop_last_char("café"), "caf")
  t.eq(keyboard.drop_last_char("tea ☕"), "tea ")
  t.eq(keyboard.drop_last_char("a"), "")
  t.eq(keyboard.drop_last_char(""), "")
end)
