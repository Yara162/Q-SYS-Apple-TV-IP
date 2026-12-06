local t = require("lib.t")
local frame = require("codec.frame")

t.test("header is type then 3-byte big-endian length", function()
  t.eq(frame.header(8, 0x123456), "\8\x12\x34\x56")
  t.eq(frame.header(frame.T.ps_start, 0), "\3\0\0\0")
end)

t.test("header rejects length over 0xFFFFFF", function()
  t.ok(not pcall(frame.header, 8, 0x1000000))
end)

t.test("frame type constants match pyatv", function()
  t.eq(frame.T.ps_start, 3); t.eq(frame.T.ps_next, 4)
  t.eq(frame.T.pv_start, 5); t.eq(frame.T.pv_next, 6)
  t.eq(frame.T.e_opack, 8)
end)

local frames = {
  { 3, "" },
  { 8, "hello" },
  { 6, ("x"):rep(300) },
}
local stream = {}
for _, f in ipairs(frames) do stream[#stream + 1] = frame.header(f[1], #f[2]) .. f[2] end
stream = table.concat(stream)

local function drain(r)
  local got = {}
  while true do
    local ty, header, payload = r:next()
    if not ty then break end
    got[#got + 1] = { ty, header, payload }
  end
  return got
end

local function check(got)
  t.eq(#got, #frames, "frame count")
  for i, f in ipairs(frames) do
    t.eq(got[i][1], f[1], "type " .. i)
    t.eq(got[i][2], frame.header(f[1], #f[2]), "header " .. i)
    t.eq(got[i][3], f[2], "payload " .. i)
  end
end

t.test("all frames pushed at once", function()
  local r = frame.reader()
  r:push(stream)
  check(drain(r))
end)

t.test("one byte at a time", function()
  local r = frame.reader()
  local got = {}
  for i = 1, #stream do
    r:push(stream:sub(i, i))
    for _, g in ipairs(drain(r)) do got[#got + 1] = g end
  end
  check(got)
end)

t.test("split at every offset", function()
  for cut = 0, #stream do
    local r = frame.reader()
    local got = {}
    r:push(stream:sub(1, cut))
    for _, g in ipairs(drain(r)) do got[#got + 1] = g end
    r:push(stream:sub(cut + 1))
    for _, g in ipairs(drain(r)) do got[#got + 1] = g end
    check(got)
  end
end)

t.test("partial header yields nothing until completed", function()
  local r = frame.reader()
  r:push("\8\0")
  t.eq(r:next(), nil)
  r:push("\0\2ab")
  local ty, _, payload = r:next()
  t.eq(ty, 8); t.eq(payload, "ab")
  t.eq(r:next(), nil)
end)

t.test("buffered reports bytes waiting", function()
  local r = frame.reader()
  r:push("\8\0\0\5abc")
  t.eq(r:next(), nil)
  t.eq(r:buffered(), 7)
end)
