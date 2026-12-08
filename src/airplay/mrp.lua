-- MRP (Media Remote Protocol) messages over the AirPlay 2 data stream, and the
-- now-playing model, ported from pyatv 0.18.0 (protocols/mrp/messages.py and
-- player_state.py). Field numbers are from pyatv's .proto files.
--
-- Builders return encoded ProtocolMessages (msg_uid: optional fixed
-- uniqueIdentifier, for tests):
--   mrp.device_info(name, device_uid, msg_uid, identifier)
--   mrp.set_connection_state(msg_uid)
--   mrp.client_updates_config(msg_uid, identifier)
--   mrp.command(cmd, options, msg_uid)      options: CommandOptions items
--   mrp.seek(seconds), mrp.set_repeat(mode), mrp.set_shuffle(mode)
--
--   local s = mrp.state()
--   s:handle(raw) -> true if the message is one the model follows
--   s:now_playing() -> { app, bundle, state, title, artist, album, genre,
--       series, duration, elapsed, timestamp, rate, repeat_mode, shuffle_mode,
--       can = { toggle, next, previous, seek, repeat, shuffle } }
--   mrp.position(np, now_unix) -> seconds, or nil without a timestamp
--
-- pyatv's rules, kept here: the active client comes from
-- SET_NOW_PLAYING_CLIENT; its active player from SET_NOW_PLAYING_PLAYER, or
-- else its "MediaRemote-DefaultPlayer". A Paused player reports Paused only
-- when it has a queue item, and Playing is refined by the playback rate.

local pb = require("codec.protobuf")
local random = require("runtime.random")

local M = {}

M.TYPE = {
  send_command = 1, set_state = 4, device_info = 15, client_updates_config = 16,
  set_connection_state = 38, set_now_playing_client = 46, set_now_playing_player = 47,
  remove_client = 53, remove_player = 54, update_client = 55, update_content_item = 56,
  set_default_supported_commands = 72,
}

-- Message type -> field number of its extension in ProtocolMessage.
local EXT = {
  [1] = 6, [4] = 9, [15] = 20, [16] = 21, [38] = 42, [46] = 50, [47] = 51,
  [53] = 57, [54] = 58, [55] = 59, [56] = 60, [72] = 75,
}

M.CMD = { toggle = 3, next = 5, previous = 6, seek = 45, change_repeat = 46, change_shuffle = 47 }

M.STATE = { playing = 1, paused = 2, stopped = 3, interrupted = 4, seeking = 5 }
M.REPEAT = { off = 1, one = 2, all = 3 }
M.SHUFFLE = { off = 1, albums = 2, songs = 3 }

M.DEFAULT_PLAYER = "MediaRemote-DefaultPlayer"
M.COCOA_EPOCH = 978307200 -- Unix time of 2001-01-01, the MRP timestamp origin

function M.uuid()
  local b = random.bytes(16)
  local h = (b:gsub(".", function(c) return string.format("%02X", c:byte()) end))
  return h:sub(1, 8) .. "-" .. h:sub(9, 12) .. "-" .. h:sub(13, 16) .. "-" .. h:sub(17, 20) .. "-" .. h:sub(21)
end

-- identifier (field 2) marks a request whose reply carries it back, as
-- pyatv's send_and_receive does.
local function message(type_, inner, msg_uid, identifier)
  local items = { { 1, "varint", type_ } }
  if identifier then items[#items + 1] = { 2, "string", identifier } end
  items[#items + 1] = { 4, "varint", 0 }
  items[#items + 1] = { 85, "string", msg_uid or M.uuid() }
  items[#items + 1] = { EXT[type_], "msg", inner }
  return pb.encode(items)
end

-- pyatv messages.device_information with its default InfoSettings (an
-- iPhone running the TV Remote app), and our name.
function M.device_info(name, device_uid, msg_uid, identifier)
  return message(M.TYPE.device_info, {
    { 1, "string", device_uid }, { 2, "string", name }, { 3, "string", "iPhone" },
    { 4, "string", "18G82" }, { 5, "string", "com.apple.TVRemote" }, { 6, "string", "344.28" },
    { 7, "varint", 1 }, { 8, "varint", 108 }, { 9, "varint", true }, { 10, "varint", true },
    { 12, "string", "com.apple.TVMusic" }, { 13, "varint", true }, { 14, "varint", true },
    { 15, "varint", true }, { 17, "varint", 2 }, { 21, "varint", 1 }, { 22, "varint", 1 },
  }, msg_uid, identifier)
end

function M.set_connection_state(msg_uid)
  return message(M.TYPE.set_connection_state, { { 1, "varint", 2 } }, msg_uid) -- Connected
end

function M.client_updates_config(msg_uid, identifier)
  return message(M.TYPE.client_updates_config, {
    { 1, "varint", true }, { 2, "varint", false }, { 3, "varint", true },
    { 4, "varint", true }, { 5, "varint", true },
  }, msg_uid, identifier)
end

-- options: CommandOptions fields as protobuf.encode items, or nil.
function M.command(cmd, options, msg_uid)
  local inner = { { 1, "varint", cmd } }
  if options then inner[2] = { 2, "msg", options } end
  return message(M.TYPE.send_command, inner, msg_uid)
end

function M.seek(position, msg_uid)
  return M.command(M.CMD.seek, { { 9, "double", position } }, msg_uid)
end

-- mode: M.REPEAT value (pyatv messages.repeat, sendOptions 0)
function M.set_repeat(mode, msg_uid)
  return M.command(M.CMD.change_repeat, { { 10, "varint", mode }, { 17, "varint", 0 } }, msg_uid)
end

-- mode: M.SHUFFLE value (pyatv messages.shuffle)
function M.set_shuffle(mode, msg_uid)
  return M.command(M.CMD.change_shuffle, { { 11, "varint", mode }, { 17, "varint", 0 } }, msg_uid)
end

-------------------------------------------------------------------- model

local State = {}
State.__index = State

function M.state()
  return setmetatable({ clients = {}, active = nil }, State)
end

local function new_player(client, id, name)
  return { client = client, id = id, name = name, commands = {}, items = {}, location = 0 }
end

local function new_client(bundle, name)
  return { bundle = bundle, name = name, players = {}, commands = {} }
end

function State:client(fields)
  local bundle = pb.str(fields, 2) or ""
  local c = self.clients[bundle]
  if not c then
    c = new_client(bundle, nil)
    self.clients[bundle] = c
  end
  local name = pb.str(fields, 7)
  if name and name ~= "" then c.name = name end
  return c
end

local function get_player(c, fields)
  local id = pb.str(fields, 1) or ""
  local p = c.players[id]
  if not p then
    p = new_player(c, id, nil)
    c.players[id] = p
  end
  local name = pb.str(fields, 2)
  if name and name ~= "" then p.name = name end
  return p
end

function State:player(path)
  return get_player(self:client(pb.msg(path, 2) or {}), pb.msg(path, 3) or {})
end

local function active_player(c)
  if c.active then return c.active end
  return c.players[M.DEFAULT_PLAYER] or new_player(c, "", nil)
end

local function commands(sc)
  local list = {}
  for _, raw in ipairs(pb.all(sc, 1)) do list[#list + 1] = pb.decode(raw) or {} end
  return list
end

local function items(raw_list)
  local list = {}
  for _, raw in ipairs(raw_list) do
    local f = pb.decode(raw) or {}
    list[#list + 1] = { id = pb.str(f, 1), md = pb.msg(f, 2) or {} }
  end
  return list
end

local handlers = {}

handlers[M.TYPE.set_state] = function(self, m)
  local p = self:player(pb.msg(m, 9) or {})
  local st = pb.int(m, 6)
  if st then p.state = st end
  local sc = pb.msg(m, 2)
  if sc then p.commands = commands(sc) end
  local q = pb.msg(m, 3)
  if q then
    p.items = items(pb.all(q, 2))
    p.location = pb.int(q, 1) or 0
  end
end

handlers[M.TYPE.update_content_item] = function(self, m)
  local p = self:player(pb.msg(m, 2) or {})
  for _, upd in ipairs(items(pb.all(m, 1))) do
    for _, existing in ipairs(p.items) do
      if upd.id == existing.id then
        for n, values in pairs(upd.md) do existing.md[n] = { values[#values] } end
      end
    end
  end
end

handlers[M.TYPE.set_now_playing_client] = function(self, m)
  self.active = self:client(pb.msg(m, 1) or {})
end

handlers[M.TYPE.set_now_playing_player] = function(self, m)
  local path = pb.msg(m, 1) or {}
  local c = self:client(pb.msg(path, 2) or {})
  c.active = get_player(c, pb.msg(path, 3) or {})
end

handlers[M.TYPE.remove_client] = function(self, m)
  local bundle = pb.str(pb.msg(m, 1), 2) or ""
  local c = self.clients[bundle]
  if c then
    self.clients[bundle] = nil
    if c == self.active then self.active = nil end
  end
end

handlers[M.TYPE.remove_player] = function(self, m)
  local path = pb.msg(m, 1) or {}
  local p = self:player(path)
  if p.id ~= "" then
    local c = p.client
    c.players[p.id] = nil
    if active_player(c).id == p.id then c.active = nil end
  end
end

handlers[M.TYPE.set_default_supported_commands] = function(self, m)
  local c = self:client(pb.msg(pb.msg(m, 9) or {}, 2) or {})
  c.commands = commands(pb.msg(m, 2) or {})
end

handlers[M.TYPE.update_client] = function(self, m)
  self:client(pb.msg(m, 1) or {})
end

-- The type of an encoded ProtocolMessage, or nil.
function M.type_of(raw)
  local f = pb.decode(raw)
  return f and pb.int(f, 1)
end

function State:handle(raw)
  local f = pb.decode(raw)
  if not f then return false end
  local type_ = pb.int(f, 1)
  local h = handlers[type_]
  if not h then return false end
  h(self, pb.msg(f, EXT[type_]) or {})
  return true
end

local function command_info(p, cmd)
  for _, list in ipairs({ p.commands, p.client.commands }) do
    for _, info in ipairs(list) do
      if pb.int(info, 1) == cmd then return info end
    end
  end
  return nil
end

local function playback_state(p, md)
  local s = p.state
  if s == nil then return nil end
  if s == M.STATE.paused then return md and s or nil end
  if s ~= M.STATE.playing then return s end
  local rate = md and pb.float(md, 39)
  if rate == nil or rate == 0 or math.abs(rate - 1) <= 1e-9 then return M.STATE.playing end
  return M.STATE.seeking
end

function State:now_playing()
  local c = self.active
  local p = c and active_player(c) or new_player(new_client("", nil), "", nil)
  local item = p.items[p.location + 1]
  local md = item and item.md
  local function can(cmd)
    local info = command_info(p, cmd)
    return info ~= nil and pb.bool(info, 2) == true
  end
  local rep = command_info(p, M.CMD.change_repeat)
  local shu = command_info(p, M.CMD.change_shuffle)
  return {
    app = c and c.name, bundle = c and c.bundle,
    state = playback_state(p, md),
    title = pb.str(md, 1), artist = pb.str(md, 7), album = pb.str(md, 6), genre = pb.str(md, 36),
    series = pb.str(md, 63), duration = pb.double(md, 14), elapsed = pb.double(md, 35),
    timestamp = pb.double(md, 74), rate = pb.float(md, 39),
    repeat_mode = rep and pb.int(rep, 10), shuffle_mode = shu and pb.int(shu, 11),
    can = {
      toggle = can(M.CMD.toggle), next = can(M.CMD.next), previous = can(M.CMD.previous),
      seek = can(M.CMD.seek), ["repeat"] = can(M.CMD.change_repeat), shuffle = can(M.CMD.change_shuffle),
    },
  }
end

-- pyatv MrpMetadata.position: elapsed time advanced by the playback rate
-- since the timestamp, while playing.
function M.position(np, now_unix)
  if not np.timestamp or np.timestamp == 0 then return nil end
  local elapsed = np.elapsed or 0
  if np.state == M.STATE.playing and np.rate and np.rate ~= 0 then
    elapsed = elapsed + np.rate * (now_unix - M.COCOA_EPOCH - np.timestamp)
  end
  return elapsed
end

return M
