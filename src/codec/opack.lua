-- OPACK, Apple's compact binary serialization used by the Companion protocol.
-- Follows pyatv's support/opack.py (the reference), with two deliberate
-- differences:
--   * The encoder never emits back-references (0xA0-0xC4). Every decoder must
--     accept unreferenced data, and pyatv's encoder and decoder disagree on
--     how references are numbered once a container precedes a repeat.
--   * The decoder only accepts tags OPACK defines; pyatv treats 0xF0-0xFF as
--     dictionaries and 0x34 as a 16-byte integer.
--
-- Lua representation:
--   null            opack.null
--   true / false    boolean
--   integer         Lua integer (negative = two's-complement uint64);
--                   a non-minimal encoding decodes as opack.sized(v, n)
--   float           Lua float (always encoded as a double, 0x36)
--   string          Lua string (UTF-8 text)
--   bytes           opack.bytes(s)   -> { data = s }
--   UUID            opack.uuid(s16)  -> { data = s16 }
--   array           opack.array{...}, or a plain table with keys 1..n
--   dictionary      opack.dict() (keeps insertion order), or any other plain
--                   table (encoded with keys sorted: strings, then numbers)
--
--   opack.encode(value) -> bytes
--   opack.decode(bytes) -> value, rest   or   nil, error
--   opack.kind(v)  -> "null" | "bool" | "int" | "float" | "string" | "bytes"
--                     | "uuid" | "array" | "dict"
--   opack.int(v)   -> number, for a plain or sized integer
--   opack.pairs(d) -> iterator over a dictionary in key order

local sched = require("sched")

local M = {}

local NullMT = { __name = "opack.null", __tostring = function() return "opack.null" end }
local BytesMT = { __name = "opack.bytes" }
local UuidMT = { __name = "opack.uuid" }
local SizedMT = { __name = "opack.sized" }
local ArrayMT = { __name = "opack.array" }
local DictMT = { __name = "opack.dict" }

M.null = setmetatable({}, NullMT)

function M.bytes(s) return setmetatable({ data = s }, BytesMT) end

function M.uuid(s)
  assert(#s == 16, "opack: uuid must be 16 bytes")
  return setmetatable({ data = s }, UuidMT)
end

function M.sized(value, size)
  assert(size == 1 or size == 2 or size == 4 or size == 8, "opack: size must be 1, 2, 4 or 8")
  return setmetatable({ value = value, size = size }, SizedMT)
end

function M.array(t) return setmetatable(t or {}, ArrayMT) end

-- Ordered dictionary: key order is kept in a side table so that the dict
-- itself only holds its entries and reads like a plain table (d._i).
local key_order = setmetatable({}, { __mode = "k" })

DictMT.__newindex = function(d, k, v)
  local order = key_order[d]
  order[#order + 1] = k
  rawset(d, k, v)
end

function M.dict()
  local d = setmetatable({}, DictMT)
  key_order[d] = {}
  return d
end

function M.pairs(d)
  local order = key_order[d]
  if not order then return pairs(d) end
  local i, seen = 0, {}
  return function()
    while true do
      i = i + 1
      local k = order[i]
      if k == nil then return nil end
      local v = rawget(d, k)
      if v ~= nil and not seen[k] then
        seen[k] = true
        return k, v
      end
    end
  end
end

local function is_sequence(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  if n == 0 then return false end
  for i = 1, n do if t[i] == nil then return false end end
  return true
end

function M.kind(v)
  local ty = type(v)
  if ty == "boolean" then return "bool" end
  if ty == "string" then return "string" end
  if ty == "number" then return math.type(v) == "integer" and "int" or "float" end
  if ty == "table" then
    local mt = getmetatable(v)
    if mt == NullMT then return "null" end
    if mt == BytesMT then return "bytes" end
    if mt == UuidMT then return "uuid" end
    if mt == SizedMT then return "int" end
    if mt == ArrayMT then return "array" end
    if mt == DictMT then return "dict" end
    if mt == nil then return is_sequence(v) and "array" or "dict" end
  end
  return nil
end

function M.int(v)
  if getmetatable(v) == SizedMT then return v.value end
  return v
end

---------------------------------------------------------------- encode

local INT_TAG = { [1] = 0x30, [2] = 0x31, [4] = 0x32, [8] = 0x33 }
local LE_FMT = { [1] = "<I1", [2] = "<I2", [3] = "<I3", [4] = "<I4", [8] = "<I8" }

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta == "string" end
    return a < b
  end)
  return keys
end

local encode

local function encode_int(v, out)
  if v >= 0 and v < 0x28 then
    out[#out + 1] = string.char(v + 8)
  elseif v >= 0 and v <= 0xFF then
    out[#out + 1] = "\x30" .. string.pack("<I1", v)
  elseif v >= 0 and v <= 0xFFFF then
    out[#out + 1] = "\x31" .. string.pack("<I2", v)
  elseif v >= 0 and v <= 0xFFFFFFFF then
    out[#out + 1] = "\x32" .. string.pack("<I4", v)
  else
    out[#out + 1] = "\x33" .. string.pack("<i8", v)
  end
end

local function encode_len(small_base, small_max, sizes, len)
  if len <= small_max then return string.char(small_base + len) end
  for _, s in ipairs(sizes) do
    if len < (1 << (8 * s[2])) then return string.char(s[1]) .. string.pack(LE_FMT[s[2]], len) end
  end
  error("opack: value too long")
end

local STR_SIZES = { { 0x61, 1 }, { 0x62, 2 }, { 0x63, 3 }, { 0x64, 4 } }
local BYTES_SIZES = { { 0x91, 1 }, { 0x92, 2 }, { 0x93, 4 }, { 0x94, 8 } }

encode = function(v, out)
  local kind = M.kind(v)
  if kind == "null" then
    out[#out + 1] = "\4"
  elseif kind == "bool" then
    out[#out + 1] = v and "\1" or "\2"
  elseif kind == "int" then
    if getmetatable(v) == SizedMT then
      out[#out + 1] = string.char(INT_TAG[v.size]) .. string.pack(v.size == 8 and "<i8" or LE_FMT[v.size], v.value)
    else
      encode_int(v, out)
    end
  elseif kind == "float" then
    out[#out + 1] = "\x36" .. string.pack("<d", v)
  elseif kind == "string" then
    out[#out + 1] = encode_len(0x40, 0x20, STR_SIZES, #v) .. v
  elseif kind == "bytes" then
    out[#out + 1] = encode_len(0x70, 0x20, BYTES_SIZES, #v.data) .. v.data
  elseif kind == "uuid" then
    out[#out + 1] = "\5" .. v.data
  elseif kind == "array" then
    local n = #v
    out[#out + 1] = string.char(0xD0 + math.min(n, 15))
    for i = 1, n do encode(v[i], out) end
    if n >= 15 then out[#out + 1] = "\3" end
  elseif kind == "dict" then
    local keys = {}
    if getmetatable(v) == DictMT then
      for k in M.pairs(v) do keys[#keys + 1] = k end
    else
      keys = sorted_keys(v)
    end
    out[#out + 1] = string.char(0xE0 + math.min(#keys, 15))
    for _, k in ipairs(keys) do
      encode(k, out)
      encode(v[k], out)
    end
    if #keys >= 15 then out[#out + 1] = "\3" end
  else
    error("opack: cannot encode " .. type(v))
  end
end

function M.encode(value)
  local out = {}
  encode(value, out)
  return table.concat(out)
end

---------------------------------------------------------------- decode

-- Each decoder returns value, next_pos; or raises a string error that
-- M.decode turns into nil, error.

local function need(data, pos, n)
  if pos + n - 1 > #data then error("opack: truncated input", 0) end
end

-- The reference table holds decoded values in order (pyatv rules: not
-- booleans, null, inline integers, arrays or dictionaries), deduplicated.
local function remember(refs, kind, raw, value)
  local key = kind .. ":" .. raw
  if not refs.seen[key] then
    refs.seen[key] = true
    refs[#refs + 1] = value
  end
end

local decode_at

decode_at = function(data, pos, refs)
  need(data, pos, 1)
  local tag = data:byte(pos)
  pos = pos + 1

  if tag == 0x01 then return true, pos end
  if tag == 0x02 then return false, pos end
  if tag == 0x04 then return M.null, pos end

  if tag == 0x05 then
    need(data, pos, 16)
    local raw = data:sub(pos, pos + 15)
    local v = M.uuid(raw)
    remember(refs, "uuid", raw, v)
    return v, pos + 16
  end

  if tag == 0x06 then -- absolute time; pyatv reads it as an integer
    need(data, pos, 8)
    local v = string.unpack("<i8", data, pos)
    remember(refs, "int", tostring(v), v)
    return v, pos + 8
  end

  if tag >= 0x08 and tag <= 0x2F then return tag - 8, pos end

  if tag >= 0x30 and tag <= 0x33 then
    local size = 1 << (tag - 0x30)
    need(data, pos, size)
    local v = string.unpack(size == 8 and "<i8" or LE_FMT[size], data, pos)
    local minimal = M.encode(v)
    local result = v
    if #minimal ~= size + 1 or minimal:byte(1) ~= tag then result = M.sized(v, size) end
    remember(refs, "int", tostring(v), result)
    return result, pos + size
  end

  if tag == 0x35 or tag == 0x36 then
    local size = tag == 0x35 and 4 or 8
    need(data, pos, size)
    local v = string.unpack(tag == 0x35 and "<f" or "<d", data, pos)
    remember(refs, "float", tostring(v), v)
    return v, pos + size
  end

  if tag >= 0x40 and tag <= 0x64 then
    local len
    if tag <= 0x60 then
      len = tag - 0x40
    else
      local n = tag - 0x60
      need(data, pos, n)
      len = string.unpack(LE_FMT[n], data, pos)
      pos = pos + n
    end
    need(data, pos, len)
    local v = data:sub(pos, pos + len - 1)
    remember(refs, "string", v, v)
    return v, pos + len
  end

  if tag >= 0x70 and tag <= 0x94 then
    local len
    if tag <= 0x90 then
      len = tag - 0x70
    else
      local n = 1 << (tag - 0x91)
      need(data, pos, n)
      len = string.unpack(LE_FMT[n], data, pos)
      pos = pos + n
    end
    need(data, pos, len)
    local raw = data:sub(pos, pos + len - 1)
    local v = M.bytes(raw)
    remember(refs, "bytes", raw, v)
    return v, pos + len
  end

  if tag >= 0xA0 and tag <= 0xC4 then
    local index
    if tag <= 0xC0 then
      index = tag - 0xA0
    else
      local n = tag - 0xC0
      need(data, pos, n)
      index = string.unpack(LE_FMT[n], data, pos)
      pos = pos + n
    end
    local v = refs[index + 1]
    if v == nil then error("opack: reference to unknown index " .. index, 0) end
    return v, pos
  end

  if tag >= 0xD0 and tag <= 0xDF then
    local count = tag & 0x0F
    local arr = M.array({})
    if count == 0x0F then
      while true do
        need(data, pos, 1)
        if data:byte(pos) == 0x03 then pos = pos + 1; break end
        arr[#arr + 1], pos = decode_at(data, pos, refs)
      end
    else
      for i = 1, count do arr[i], pos = decode_at(data, pos, refs) end
    end
    return arr, pos
  end

  if tag >= 0xE0 and tag <= 0xEF then
    local count = tag & 0x0F
    local d = M.dict()
    local k, v
    if count == 0x0F then
      while true do
        need(data, pos, 1)
        if data:byte(pos) == 0x03 then pos = pos + 1; break end
        k, pos = decode_at(data, pos, refs)
        v, pos = decode_at(data, pos, refs)
        d[k] = v
      end
    else
      for _ = 1, count do
        k, pos = decode_at(data, pos, refs)
        v, pos = decode_at(data, pos, refs)
        d[k] = v
      end
    end
    return d, pos
  end

  error(string.format("opack: unknown tag 0x%02x", tag), 0)
end

function M.decode(data)
  -- Decoding costs about 6 Lua instructions per byte (measured on a 117-app
  -- list); reserve that from the scheduler budget first.
  sched.tick(6 * #data + 200)
  local ok, value, pos = pcall(decode_at, data, 1, { seen = {} })
  if not ok then
    if type(value) == "string" and value:sub(1, 6) == "opack:" then return nil, value end
    return nil, "opack: " .. tostring(value)
  end
  return value, data:sub(pos)
end

return M
