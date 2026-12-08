local t = require("lib.t")
local pb = require("codec.protobuf")
local vectors = dofile("tests/vectors/protobuf.lua")
local H = t.unhex

local V = {}
for _, v in ipairs(vectors) do V[v.kind] = H(v.packed) end

local function header(type_, uid)
  return { { 1, "varint", type_ }, { 4, "varint", 0 }, { 85, "string", uid } }
end

local function with(items, extra)
  for _, it in ipairs(extra) do items[#items + 1] = it end
  return items
end

t.test("varint encodes small, multi-byte and negative values", function()
  t.eq(pb.varint(0), "\0")
  t.eq(pb.varint(127), "\127")
  t.eq(pb.varint(300), "\172\2")
  t.eq(#pb.varint(-1), 10)
  local v, nextpos = pb.read_varint(pb.varint(-1), 1)
  t.eq(v, -1); t.eq(nextpos, 11)
end)

t.test("seek_to_position encodes byte-identical to pyatv", function()
  local bytes = pb.encode(with(header(1, "00000000-0000-0000-0000-000000000002"), {
    { 6, "msg", { { 1, "varint", 45 }, { 2, "msg", { { 9, "double", 42.5 } } } } },
  }))
  t.eq(t.hex(bytes), t.hex(V.seek))
end)

t.test("set_connection_state encodes byte-identical to pyatv", function()
  local bytes = pb.encode(with(header(38, "00000000-0000-0000-0000-000000000003"), {
    { 42, "msg", { { 1, "varint", 2 } } },
  }))
  t.eq(t.hex(bytes), t.hex(V.connection_state))
end)

t.test("client_updates_config encodes byte-identical to pyatv", function()
  local bytes = pb.encode(with(header(16, "00000000-0000-0000-0000-000000000004"), {
    { 21, "msg", { { 1, "varint", true }, { 2, "varint", false }, { 3, "varint", true },
                   { 4, "varint", true }, { 5, "varint", true } } },
  }))
  t.eq(t.hex(bytes), t.hex(V.updates_config))
end)

t.test("decode reads the seek command back", function()
  local f = assert(pb.decode(V.seek))
  t.eq(pb.int(f, 1), 1)
  t.eq(pb.str(f, 85), "00000000-0000-0000-0000-000000000002")
  local cmd = pb.msg(f, 6)
  t.eq(pb.int(cmd, 1), 45)
  t.eq(pb.double(pb.msg(cmd, 2), 9), 42.5)
end)

t.test("decode reads the device info message", function()
  local f = assert(pb.decode(V.device_info))
  t.eq(pb.int(f, 1), 15)
  local d = pb.msg(f, 20)
  t.eq(pb.str(d, 1), "0a0b0c0d-1111-2222-3333-444455556666")
  t.eq(pb.str(d, 2), "The Q-SYS IP Plugin")
  t.eq(pb.str(d, 4), "18G82")
  t.eq(pb.bool(d, 9), true)
  t.eq(pb.int(d, 8), 108)
end)

t.test("decode reads a Music SET_STATE with a 6 KB blob", function()
  local f = assert(pb.decode(V.set_state))
  t.eq(pb.int(f, 1), 4)
  local s = pb.msg(f, 9)
  t.eq(pb.str(s, 5), "Music")
  t.eq(pb.int(s, 6), 1)
  local cmds = pb.all(pb.msg(s, 2), 1)
  t.eq(#cmds, 6)
  local seen = {}
  for _, raw in ipairs(cmds) do
    local c = pb.decode(raw)
    seen[pb.int(c, 1)] = c
  end
  t.eq(pb.bool(seen[45], 2), true)
  t.eq(pb.bool(seen[18], 2), false)
  t.eq(pb.int(seen[47], 11), 3)
  t.eq(pb.int(seen[46], 10), 1)
  local item = pb.decode(pb.all(pb.msg(s, 3), 2)[1])
  t.eq(pb.str(item, 1), "T9SWJRMan::rL5cNctRi")
  local md = pb.msg(item, 2)
  t.eq(pb.str(md, 1), "Acid Pogo (feat. Sofiloud)")
  t.eq(pb.str(md, 6), "Acid Pogo (feat. Sofiloud) - Single")
  t.eq(pb.str(md, 7), "Steve Aoki & Reinier Zonneveld")
  t.eq(pb.str(md, 36), "Techno")
  t.eq(pb.double(md, 14), 122.32394557823129)
  t.eq(pb.double(md, 35), 29.698187047)
  t.eq(pb.float(md, 39), 1.0)
  t.eq(pb.double(md, 74), 818387898.642222)
  local path = pb.msg(s, 9)
  t.eq(pb.str(pb.msg(path, 2), 2), "com.apple.TVMusic")
  t.eq(pb.str(pb.msg(path, 3), 1), "Music")
end)

t.test("decoding a 10 KB message stays far under the Core budget", function()
  local blob = string.rep("x", 10000)
  local bytes = pb.encode({ { 1, "varint", 4 }, { 9, "msg", { { 3, "msg", { { 2, "msg", {
    { 1, "string", "id" }, { 2, "msg", { { 1, "string", "t" }, { 90, "bytes", blob } } } } } } } } } })
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 1)
  local f = pb.decode(bytes)
  local md = pb.msg(pb.decode(pb.all(pb.msg(pb.msg(f, 9), 3), 2)[1]), 2)
  debug.sethook()
  t.eq(pb.str(md, 1), "t")
  t.eq(#pb.str(md, 90), 10000)
  t.ok(count < 5000, "instructions " .. count)
end)

t.test("decode rejects truncated input", function()
  t.eq((pb.decode("\8")), nil)
  t.eq((pb.decode("\10\5ab")), nil)
  t.eq((pb.decode("\9abc")), nil)
  t.eq((pb.decode("\11")), nil) -- wire type 3 (groups) unsupported
end)
