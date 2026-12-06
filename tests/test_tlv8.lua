local t = require("lib.t")
local tlv8 = require("codec.tlv8")
local vectors = dofile("tests/vectors/tlv8.lua")
local H = t.unhex

local function items_of(v)
  local items = {}
  for i, it in ipairs(v.items_lua) do items[i] = { it[1], H(it[2]) } end
  return items
end

for i, v in ipairs(vectors) do
  local items = items_of(v)
  local sizes = {}
  for _, it in ipairs(items) do sizes[#sizes + 1] = #it[2] end
  local name = "pyatv write_tlv " .. i .. " (value sizes " .. table.concat(sizes, ",") .. ")"
  t.test(name .. " encode", function()
    t.eq(tlv8.encode(items), H(v.encoded))
  end)
  t.test(name .. " decode", function()
    local d = tlv8.decode(H(v.encoded))
    for _, it in ipairs(items) do t.eq(d[it[1]], it[2], "type " .. it[1]) end
  end)
end

t.test("zero-length value encodes as tag, 0 and decodes to empty", function()
  t.eq(tlv8.encode({ { 7, "" } }), "\7\0")
  t.eq(tlv8.decode("\7\0")[7], "")
end)

t.test("decode of truncated header fails", function()
  local d, err = tlv8.decode("\6")
  t.eq(d, nil); t.ok(err)
end)

t.test("decode of truncated value fails", function()
  local d, err = tlv8.decode("\6\5ab")
  t.eq(d, nil); t.ok(err)
end)

t.test("decode of empty input is an empty table", function()
  t.eq(next(tlv8.decode("")), nil)
end)

t.test("type constants", function()
  t.eq(tlv8.T.state, 6); t.eq(tlv8.T.signature, 10); t.eq(tlv8.T.encrypted_data, 5)
end)
