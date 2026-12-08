-- Protocol Buffers wire format, schemaless, for the MRP messages carried over
-- AirPlay 2. Field numbers come from pyatv's .proto files (see airplay/mrp.lua).
--
--   protobuf.decode(bytes) -> fields | nil, err
--     fields[n] is the list of raw values seen for field n, in order:
--     varint -> integer (64-bit two's complement, as Lua 5.3 integers wrap)
--     fixed64 -> 8-byte string, fixed32 -> 4-byte string (see double/float)
--     length-delimited -> string (a submessage, bytes or text; decode on use)
--     Large length-delimited fields are skipped with one string.sub, so an
--     unknown multi-KB blob costs a handful of VM instructions.
--
--   Helpers take decoded fields and a field number and return the LAST value
--   (protobuf's rule for repeated scalars in a singular field), or nil:
--     str, int, bool, double, float, msg (decodes the submessage), all (list).
--
--   protobuf.encode({ {n, kind, value}, ... }) -> bytes, fields in list order.
--     kind: "varint" (integer or boolean), "string"/"bytes", "double",
--     "float", "msg" (value is a list for encode, or already-encoded bytes).

local M = {}

local byte, char, sub, unpack, pack = string.byte, string.char, string.sub, string.unpack, string.pack

local function read_varint(data, pos)
  local result, shift = 0, 0
  for i = pos, pos + 9 do
    local b = byte(data, i)
    if not b then return nil, "protobuf: truncated varint" end
    result = result | ((b & 0x7F) << shift)
    if b < 0x80 then return result, i + 1 end
    shift = shift + 7
  end
  return nil, "protobuf: varint too long"
end
M.read_varint = read_varint

function M.decode(data)
  local fields, pos, len = {}, 1, #data
  while pos <= len do
    local key, err = read_varint(data, pos)
    if not key then return nil, err end
    pos = err
    local n, wire = key >> 3, key & 7
    if n == 0 then return nil, "protobuf: field number 0" end
    local value
    if wire == 0 then
      value, err = read_varint(data, pos)
      if not value then return nil, err end
      pos = err
    elseif wire == 2 then
      local size
      size, err = read_varint(data, pos)
      if not size then return nil, err end
      pos = err
      if size < 0 or pos + size - 1 > len then return nil, "protobuf: truncated field " .. n end
      value = sub(data, pos, pos + size - 1)
      pos = pos + size
    elseif wire == 1 or wire == 5 then
      local size = wire == 1 and 8 or 4
      if pos + size - 1 > len then return nil, "protobuf: truncated field " .. n end
      value = sub(data, pos, pos + size - 1)
      pos = pos + size
    else
      return nil, "protobuf: unsupported wire type " .. wire
    end
    local list = fields[n]
    if list then list[#list + 1] = value else fields[n] = { value } end
  end
  return fields
end

local function last(fields, n)
  local list = fields and fields[n]
  return list and list[#list]
end

function M.str(fields, n)
  local v = last(fields, n)
  return type(v) == "string" and v or nil
end

function M.int(fields, n)
  local v = last(fields, n)
  return math.type(v) == "integer" and v or nil
end

function M.bool(fields, n)
  local v = M.int(fields, n)
  if v == nil then return nil end
  return v ~= 0
end

function M.double(fields, n)
  local v = last(fields, n)
  if type(v) == "string" and #v == 8 then return (unpack("<d", v)) end
  return nil
end

function M.float(fields, n)
  local v = last(fields, n)
  if type(v) == "string" and #v == 4 then return (unpack("<f", v)) end
  return nil
end

-- Decodes the last occurrence of submessage n; nil if absent or malformed.
function M.msg(fields, n)
  local v = last(fields, n)
  if type(v) ~= "string" then return nil end
  return (M.decode(v))
end

function M.all(fields, n)
  return fields and fields[n] or {}
end

local function varint(v)
  local out = {}
  repeat
    local b = v & 0x7F
    v = v >> 7 -- logical shift: negative values take 10 bytes, as protobuf does
    out[#out + 1] = v ~= 0 and (b | 0x80) or b
  until v == 0
  return char(table.unpack(out))
end
M.varint = varint

function M.encode(items)
  local out = {}
  for _, item in ipairs(items) do
    local n, kind, value = item[1], item[2], item[3]
    if kind == "varint" then
      if value == true then value = 1 elseif value == false then value = 0 end
      out[#out + 1] = varint(n << 3) .. varint(math.tointeger(value))
    elseif kind == "double" then
      out[#out + 1] = varint((n << 3) | 1) .. pack("<d", value)
    elseif kind == "float" then
      out[#out + 1] = varint((n << 3) | 5) .. pack("<f", value)
    elseif kind == "string" or kind == "bytes" or kind == "msg" then
      if type(value) == "table" then value = M.encode(value) end
      out[#out + 1] = varint((n << 3) | 2) .. varint(#value) .. value
    else
      error("protobuf: unknown kind " .. tostring(kind))
    end
  end
  return table.concat(out)
end

return M
