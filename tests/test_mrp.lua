local t = require("lib.t")
local mrp = require("airplay.mrp")
local H = t.unhex

local PB = {}
for _, v in ipairs(dofile("tests/vectors/protobuf.lua")) do PB[v.kind] = v.packed end
local CAPTURE = dofile("tests/vectors/mrp_capture.lua")

local function uid(n) return string.format("00000000-0000-0000-0000-%012d", n) end

t.test("device_info matches pyatv's device_information", function()
  t.eq(t.hex(mrp.device_info("The Q-SYS IP Plugin", "0a0b0c0d-1111-2222-3333-444455556666", uid(1))),
    PB.device_info)
end)

t.test("startup messages match pyatv", function()
  t.eq(t.hex(mrp.set_connection_state(uid(3))), PB.connection_state)
  t.eq(t.hex(mrp.client_updates_config(uid(4))), PB.updates_config)
end)

t.test("commands match pyatv", function()
  t.eq(t.hex(mrp.seek(42.5, uid(2))), PB.seek)
  t.eq(t.hex(mrp.set_repeat(mrp.REPEAT.all, uid(5))), PB.repeat_all)
  t.eq(t.hex(mrp.set_shuffle(mrp.SHUFFLE.songs, uid(6))), PB.shuffle_songs)
  t.eq(t.hex(mrp.command(mrp.CMD.next, nil, uid(7))), PB.next)
end)

t.test("uuid is upper-case 8-4-4-4-12 hex", function()
  t.ok(mrp.uuid():match("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"))
  t.eq(mrp.uuid():find("%l"), nil)
end)

t.test("the captured message sequence follows pyatv's PlayerStateManager", function()
  local s = mrp.state()
  for i, v in ipairs(CAPTURE) do
    t.eq(s:handle(H(v.packed)), true, "message " .. i .. " handled")
    local np, e = s:now_playing(), v.expect
    for _, k in ipairs({ "app", "bundle", "state", "title", "artist", "album", "genre", "series",
                         "duration", "elapsed", "timestamp", "rate", "repeat_mode", "shuffle_mode" }) do
      t.eq(np[k], e[k], "message " .. i .. " (" .. v.name .. ") " .. k)
    end
    for k, want in pairs(e.can) do
      t.eq(np.can[k], want, "message " .. i .. " can." .. k)
    end
  end
end)

t.test("the Plex step shows the paused episode", function()
  local s = mrp.state()
  for i = 1, 11 do s:handle(H(CAPTURE[i].packed)) end
  local np = s:now_playing()
  t.eq(np.app, "Plex"); t.eq(np.title, "What It Takes"); t.eq(np.artist, "Succession")
  t.eq(np.state, mrp.STATE.paused); t.eq(np.duration, 3527.84)
end)

t.test("Music Set State decodes with a 6 KB blob", function()
  local s = mrp.state()
  t.eq(s:handle(H(PB.set_state)), true)
  -- Not active until SET_NOW_PLAYING_CLIENT names com.apple.TVMusic.
  t.eq(s:now_playing().title, nil)
  t.ok(s.clients["com.apple.TVMusic"].players.Music.items[1])
end)

t.test("unknown and malformed messages are ignored", function()
  local s = mrp.state()
  t.eq(s:handle(H(PB.device_info)), false)
  t.eq(s:handle("\8"), false)
end)

t.test("position advances with the rate only while playing", function()
  local base = { timestamp = 1000, elapsed = 10, rate = 1, state = mrp.STATE.playing }
  t.eq(mrp.position(base, mrp.COCOA_EPOCH + 1005.5), 15.5)
  base.state = mrp.STATE.paused
  t.eq(mrp.position(base, mrp.COCOA_EPOCH + 1005.5), 10)
  t.eq(mrp.position({ elapsed = 3 }, 0), nil)
end)

t.test("unpacking and handling a frame with the 6 KB Set State stays small", function()
  local ds = require("airplay.datastream")
  local frame
  for _, v in ipairs(dofile("tests/vectors/datastream.lua")) do
    if v.kind == "sync2" then frame = H(v.packed) end
  end
  local s = mrp.state()
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 1)
  local r = ds.reader()
  r:push(frame)
  for _, m in ipairs(ds.protobufs(r:next().payload)) do s:handle(m) end
  local np = s:now_playing()
  debug.sethook()
  t.eq(np.title, nil)
  t.ok(count < 30000, "instructions " .. count)
  print(string.format("      6 KB Set State frame: %d instructions", count))
end)
