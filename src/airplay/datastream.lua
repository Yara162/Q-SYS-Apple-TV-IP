-- AirPlay 2 data stream channel frames, which carry MRP protobuf messages
-- (pyatv protocols/airplay/channels.py). Each frame is a 32-byte big-endian
-- header (size including the header, a 12-byte type "sync" or "rply" padded
-- with zeros, a 4-byte command "comm" or zeros, seqno, padding) and a payload:
-- a binary plist {params = {data = <protobuf messages>}}. Inside, each
-- message is prefixed with its varint length, except that a message starting
-- with 0x08 (field 1, the type) takes the rest of the data unprefixed.
--
--   datastream.encode_sync(seqno, protobufs) -> bytes  (protobufs: list of
--                                                       encoded messages)
--   datastream.encode_reply(seqno) -> bytes
--   local r = datastream.reader()
--   r:push(plaintext); r:next() -> frame | nil
--       frame = {type = "sync" | "rply" | ..., command, seqno, payload}
--   datastream.protobufs(payload) -> list of encoded messages (empty when
--                                    the payload has no params.data)

local bplist = require("codec.bplist")
local pb = require("codec.protobuf")

local M = {}

M.HEADER = 32
local FMT = ">I4c12c4I8I4"

local function frame(type_, command, seqno, payload)
  return string.pack(FMT, M.HEADER + #payload, type_ .. ("\0"):rep(12 - #type_),
    command, seqno, 0) .. payload
end

function M.encode_sync(seqno, protobufs)
  local parts = {}
  for _, m in ipairs(protobufs) do parts[#parts + 1] = pb.varint(#m) .. m end
  local payload = bplist.encode(bplist.dict({
    { "params", bplist.dict({ { "data", bplist.data(table.concat(parts)) } }) },
  }))
  return frame("sync", "comm", seqno, payload)
end

function M.encode_reply(seqno)
  return frame("rply", "\0\0\0\0", seqno, "")
end

local Reader = {}
Reader.__index = Reader

function M.reader()
  return setmetatable({ buf = "" }, Reader)
end

function Reader:push(bytes)
  self.buf = self.buf .. bytes
end

function Reader:next()
  if #self.buf < M.HEADER then return nil end
  local size, type_, command, seqno = string.unpack(FMT, self.buf)
  if size < M.HEADER then
    error("datastream: bad frame size " .. size)
  end
  if #self.buf < size then return nil end
  local payload = self.buf:sub(M.HEADER + 1, size)
  self.buf = self.buf:sub(size + 1)
  return { type = (type_:gsub("%z+$", "")), command = (command:gsub("%z+$", "")),
           seqno = seqno, payload = payload }
end

function M.protobufs(payload)
  if #payload == 0 then return {} end
  local plist = bplist.decode(payload)
  local params = type(plist) == "table" and plist.params
  local data = type(params) == "table" and params.data
  if bplist.is_data(data) then data = data.data end
  if type(data) ~= "string" then return {} end
  local out, pos = {}, 1
  while pos <= #data do
    if data:byte(pos) == 0x08 then
      out[#out + 1] = data:sub(pos)
      break
    end
    local len, start = pb.read_varint(data, pos)
    if not len or start + len - 1 > #data then break end
    out[#out + 1] = data:sub(start, start + len - 1)
    pos = start + len
  end
  return out
end

return M
