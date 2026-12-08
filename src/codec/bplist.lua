-- Apple binary property lists ("bplist00"), as used inside the Companion
-- text-input (RTI) messages: NSKeyedArchiver archives that carry the text
-- field's session id and contents.
--
-- The encoder follows Python plistlib's binary writer step by step, so its
-- output is byte-identical to plistlib's for the same values (scalars are
-- shared, dictionaries list all keys before values, sizes are minimal).
--
-- Lua representation:
--   string               Lua string (UTF-8; written as ASCII or UTF-16BE)
--   integer / real       Lua integer / float
--   true / false         boolean
--   data                 bplist.data(bytes)        -> { data = bytes }
--   UID                  bplist.uid(n)             -> { uid = n }
--   array                bplist.array{...} or a plain sequence
--   dictionary           bplist.dict{ {k, v}, ... } (ordered); decoded
--                        dictionaries are plain tables with string keys
--
--   bplist.encode(value) -> bytes
--   bplist.decode(bytes) -> value | nil, err
--   bplist.archive_get(archive, path) -> value | nil
--       follow keys from $top through UID references (pyatv's
--       read_archive_properties)

local M = {}

local DataMT, UidMT, DictMT, ArrayMT = {}, {}, {}, {}

function M.data(s) return setmetatable({ data = s }, DataMT) end
function M.uid(n) return setmetatable({ uid = n }, UidMT) end
function M.dict(pairs_list) return setmetatable({ pairs = pairs_list }, DictMT) end
function M.array(t) return setmetatable(t, ArrayMT) end
function M.is_data(v) return getmetatable(v) == DataMT end
function M.is_uid(v) return getmetatable(v) == UidMT end

---------------------------------------------------------------- UTF-8/16

local function is_ascii(s) return not s:find("[\128-\255]") end

local function utf8_to_utf16be(s)
  local out = {}
  for _, cp in utf8.codes(s) do
    if cp >= 0x10000 then
      cp = cp - 0x10000
      out[#out + 1] = string.pack(">I2I2", 0xD800 | (cp >> 10), 0xDC00 | (cp & 0x3FF))
    else
      out[#out + 1] = string.pack(">I2", cp)
    end
  end
  return table.concat(out)
end

local function utf16be_to_utf8(s)
  local out, i = {}, 1
  while i + 1 <= #s do
    local u = string.unpack(">I2", s, i)
    i = i + 2
    if u >= 0xD800 and u <= 0xDBFF and i + 1 <= #s then
      local lo = string.unpack(">I2", s, i)
      if lo >= 0xDC00 and lo <= 0xDFFF then
        u = 0x10000 + ((u - 0xD800) << 10) + (lo - 0xDC00)
        i = i + 2
      end
    end
    out[#out + 1] = utf8.char(u)
  end
  return table.concat(out)
end

---------------------------------------------------------------- encode

local function count_to_size(n)
  if n < 1 << 8 then return 1 end
  if n < 1 << 16 then return 2 end
  if n < 1 << 32 then return 4 end
  return 8
end

local SIZE_FMT = { [1] = ">I1", [2] = ">I2", [4] = ">I4", [8] = ">I8" }

local function kind(v)
  local t = type(v)
  if t == "string" then return "string" end
  if t == "boolean" then return "bool" end
  if t == "number" then return math.type(v) == "integer" and "int" or "real" end
  local mt = getmetatable(v)
  if mt == DataMT then return "data" end
  if mt == UidMT then return "uid" end
  if mt == DictMT then return "dict" end
  if t == "table" then return "array" end
  error("bplist: cannot encode " .. t)
end

-- plistlib shares equal scalars (str, int, float, bytes, bool); containers
-- and UIDs are shared only when they are the same object.
local function scalar_key(v, k)
  if k == "string" then return "s" .. v end
  if k == "int" then return "i" .. v end
  if k == "real" then return "r" .. string.format("%a", v) end
  if k == "bool" then return v and "bt" or "bf" end
  if k == "data" then return "d" .. v.data end
  return nil
end

local function size_header(token, n)
  if n < 15 then return string.char(token | n) end
  if n < 1 << 8 then return string.pack(">BBB", token | 0xF, 0x10, n) end
  if n < 1 << 16 then return string.pack(">BBI2", token | 0xF, 0x11, n) end
  if n < 1 << 32 then return string.pack(">BBI4", token | 0xF, 0x12, n) end
  return string.pack(">BBI8", token | 0xF, 0x13, n)
end

function M.encode(root)
  local objs, ids = {}, {}

  local function ref_of(v)
    local key = scalar_key(v, kind(v))
    return ids[key or v]
  end

  local function flatten(v)
    local k = kind(v)
    local key = scalar_key(v, k)
    if ids[key or v] then return end
    objs[#objs + 1] = v
    ids[key or v] = #objs - 1
    if k == "dict" then
      for _, kv in ipairs(v.pairs) do flatten(kv[1]) end
      for _, kv in ipairs(v.pairs) do flatten(kv[2]) end
    elseif k == "array" then
      for _, item in ipairs(v) do flatten(item) end
    end
  end
  flatten(root)

  local ref_size = count_to_size(#objs)
  local ref_fmt = SIZE_FMT[ref_size]
  local out, offsets, pos = { "bplist00" }, {}, 8

  local function emit(s)
    out[#out + 1] = s
    pos = pos + #s
  end

  for i, v in ipairs(objs) do
    offsets[i] = pos
    local k = kind(v)
    if k == "bool" then
      emit(v and "\9" or "\8")
    elseif k == "int" then
      if v < 0 then emit("\19" .. string.pack(">i8", v))
      elseif v < 1 << 8 then emit("\16" .. string.pack(">I1", v))
      elseif v < 1 << 16 then emit("\17" .. string.pack(">I2", v))
      elseif v < 1 << 32 then emit("\18" .. string.pack(">I4", v))
      else emit("\19" .. string.pack(">i8", v)) end
    elseif k == "real" then
      emit("\35" .. string.pack(">d", v))
    elseif k == "data" then
      emit(size_header(0x40, #v.data) .. v.data)
    elseif k == "string" then
      if is_ascii(v) then
        emit(size_header(0x50, #v) .. v)
      else
        local u = utf8_to_utf16be(v)
        emit(size_header(0x60, #u // 2) .. u)
      end
    elseif k == "uid" then
      local n = v.uid
      if n < 1 << 8 then emit(string.pack(">BI1", 0x80, n))
      elseif n < 1 << 16 then emit(string.pack(">BI2", 0x81, n))
      elseif n < 1 << 32 then emit(string.pack(">BI4", 0x83, n))
      else emit(string.pack(">BI8", 0x87, n)) end
    elseif k == "array" then
      local refs = {}
      for j, item in ipairs(v) do refs[j] = string.pack(ref_fmt, ref_of(item)) end
      emit(size_header(0xA0, #v) .. table.concat(refs))
    else -- dict
      local krefs, vrefs = {}, {}
      for j, kv in ipairs(v.pairs) do
        krefs[j] = string.pack(ref_fmt, ref_of(kv[1]))
        vrefs[j] = string.pack(ref_fmt, ref_of(kv[2]))
      end
      emit(size_header(0xD0, #v.pairs) .. table.concat(krefs) .. table.concat(vrefs))
    end
  end

  local table_offset = pos
  local offset_size = count_to_size(table_offset)
  local offset_fmt = SIZE_FMT[offset_size]
  for i = 1, #objs do out[#out + 1] = string.pack(offset_fmt, offsets[i]) end
  out[#out + 1] = string.pack(">I5BBBI8I8I8", 0, 0, offset_size, ref_size, #objs, ref_of(root), table_offset)
  return table.concat(out)
end

---------------------------------------------------------------- decode

local function decode(data)
  if #data < 40 or data:sub(1, 8) ~= "bplist00" then error("bplist: not a binary plist", 0) end
  local offset_size, ref_size, count, top, table_offset = string.unpack(">BBI8I8I8", data, #data - 25)
  if offset_size < 1 or offset_size > 8 or ref_size < 1 or ref_size > 8 then error("bplist: bad trailer", 0) end
  if table_offset + count * offset_size > #data - 32 then error("bplist: offset table out of range", 0) end
  local function uint(pos, n)
    if pos + n - 1 > #data then error("bplist: truncated", 0) end
    local v = 0
    for i = 0, n - 1 do v = (v << 8) | data:byte(pos + i) end
    return v
  end
  local function offset_of(ref)
    if ref >= count then error("bplist: reference out of range", 0) end
    return uint(table_offset + 1 + ref * offset_size, offset_size) + 1
  end

  local depth = 0
  local read

  local function length(pos, low)
    if low ~= 0xF then return low, pos end
    local marker = data:byte(pos)
    if not marker or marker & 0xF0 ~= 0x10 then error("bplist: bad length", 0) end
    local n = 1 << (marker & 0x0F)
    return uint(pos + 1, n), pos + 1 + n
  end

  read = function(ref)
    depth = depth + 1
    if depth > 64 then error("bplist: nested too deeply", 0) end
    local pos = offset_of(ref)
    local marker = data:byte(pos)
    if not marker then error("bplist: truncated", 0) end
    local hi, lo = marker >> 4, marker & 0x0F
    local v
    if marker == 0x08 then v = false
    elseif marker == 0x09 then v = true
    elseif hi == 0x1 then
      local n = 1 << lo
      if n == 8 then v = string.unpack(">i8", data, pos + 1) else v = uint(pos + 1, n) end
    elseif hi == 0x2 then
      v = lo == 2 and string.unpack(">f", data, pos + 1) or string.unpack(">d", data, pos + 1)
    elseif hi == 0x4 then
      local n, p = length(pos + 1, lo)
      if p + n - 1 > #data then error("bplist: truncated data", 0) end
      v = M.data(data:sub(p, p + n - 1))
    elseif hi == 0x5 then
      local n, p = length(pos + 1, lo)
      if p + n - 1 > #data then error("bplist: truncated string", 0) end
      v = data:sub(p, p + n - 1)
    elseif hi == 0x6 then
      local n, p = length(pos + 1, lo)
      if p + 2 * n - 1 > #data then error("bplist: truncated string", 0) end
      v = utf16be_to_utf8(data:sub(p, p + 2 * n - 1))
    elseif hi == 0x8 then
      v = M.uid(uint(pos + 1, lo + 1))
    elseif hi == 0xA then
      local n, p = length(pos + 1, lo)
      v = M.array({})
      for i = 1, n do v[i] = read(uint(p + (i - 1) * ref_size, ref_size)) end
    elseif hi == 0xD then
      local n, p = length(pos + 1, lo)
      v = {}
      for i = 1, n do
        local key = read(uint(p + (i - 1) * ref_size, ref_size))
        v[key] = read(uint(p + (n + i - 1) * ref_size, ref_size))
      end
    else
      error(string.format("bplist: unsupported marker 0x%02x", marker), 0)
    end
    depth = depth - 1
    return v
  end
  return read(top)
end

function M.decode(data)
  local ok, v = pcall(decode, data)
  if not ok then return nil, tostring(v) end
  return v
end

function M.archive_get(archive, path)
  if type(archive) ~= "table" or type(archive["$objects"]) ~= "table" then return nil end
  local objects = archive["$objects"]
  local element = archive["$top"]
  for _, key in ipairs(path) do
    if type(element) ~= "table" then return nil end
    element = element[key]
    if M.is_uid(element) then element = objects[element.uid + 1] end
    if element == nil then return nil end
  end
  return element
end

return M
