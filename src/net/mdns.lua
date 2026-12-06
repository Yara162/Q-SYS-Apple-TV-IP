-- Minimal DNS / mDNS for finding Apple TVs' Companion service.
--
-- Queries are "legacy unicast" mDNS (RFC 6762 section 6.7): sent from an
-- ordinary UDP port to 224.0.0.251:5353 (or straight to a known Apple TV's
-- IP on port 5353), so responders answer by unicast to that port and the
-- Core's own mDNS responder on 5353 is not in the way.
--
--   mdns.SERVICE                    "_companion-link._tcp.local"
--   mdns.T                          record type numbers (A, PTR, TXT, SRV)
--   mdns.query(id, names, qtype) -> bytes
--                                   one question per name (default PTR)
--   mdns.parse(bytes) -> msg | nil, err
--       msg.id; msg.records = { {name, type, ttl, data}, ... }
--       data: PTR -> name string; SRV -> {priority, weight, port, target};
--             A -> "a.b.c.d"; TXT -> {key = value}; others -> raw bytes
--   mdns.services(msg) -> { {name, port, host, ip, txt}, ... }
--       one entry per PTR answer for mdns.SERVICE; name is the instance
--       name without the service suffix; fields missing from the message
--       are nil

local M = {}

M.SERVICE = "_companion-link._tcp.local"
M.T = { A = 1, PTR = 12, TXT = 16, SRV = 33 }

local function encode_name(name)
  local out = {}
  for label in name:gmatch("[^.]+") do out[#out + 1] = string.char(#label) .. label end
  out[#out + 1] = "\0"
  return table.concat(out)
end

function M.query(id, names, qtype)
  local out = { string.pack(">I2I2I2I2I2I2", id, 0, #names, 0, 0, 0) }
  for _, name in ipairs(names) do
    out[#out + 1] = encode_name(name) .. string.pack(">I2I2", qtype or M.T.PTR, 1)
  end
  return table.concat(out)
end

-- Read a possibly compressed name at pos; returns name, next_pos.
local function read_name(data, pos)
  local labels, jumps, next_pos = {}, 0, nil
  while true do
    local len = data:byte(pos)
    if not len then error("dns: truncated name", 0) end
    if len == 0 then
      pos = pos + 1
      break
    elseif len & 0xC0 == 0xC0 then
      local b2 = data:byte(pos + 1)
      if not b2 then error("dns: truncated pointer", 0) end
      local target = ((len & 0x3F) << 8 | b2) + 1
      if target > #data then error("dns: pointer past the end", 0) end
      jumps = jumps + 1
      if jumps > 20 then error("dns: pointer loop", 0) end
      next_pos = next_pos or pos + 2
      pos = target
    else
      if pos + len > #data then error("dns: truncated label", 0) end
      labels[#labels + 1] = data:sub(pos + 1, pos + len)
      pos = pos + 1 + len
    end
  end
  return table.concat(labels, "."), next_pos or pos
end

local function need(data, pos, n)
  if pos + n - 1 > #data then error("dns: truncated message", 0) end
end

local function parse_txt(data, pos, len)
  local txt, stop = {}, pos + len
  while pos < stop do
    local n = data:byte(pos)
    local item = data:sub(pos + 1, pos + n)
    local k, v = item:match("^([^=]*)=(.*)$")
    if k then txt[k] = v elseif item ~= "" then txt[item] = true end
    pos = pos + 1 + n
  end
  return txt
end

local function parse(data)
  need(data, 1, 12)
  local id, _, qd, an, ns, ar = string.unpack(">I2I2I2I2I2I2", data, 1)
  local pos = 13
  for _ = 1, qd do
    local _, p = read_name(data, pos)
    need(data, p, 4)
    pos = p + 4
  end
  local records = {}
  for _ = 1, an + ns + ar do
    local name, p = read_name(data, pos)
    need(data, p, 10)
    local rtype, _, ttl, rdlen = string.unpack(">I2I2I4I2", data, p)
    p = p + 10
    need(data, p, rdlen)
    local rdata
    if rtype == M.T.PTR then
      rdata = read_name(data, p)
    elseif rtype == M.T.SRV then
      local prio, weight, port = string.unpack(">I2I2I2", data, p)
      rdata = { priority = prio, weight = weight, port = port, target = (read_name(data, p + 6)) }
    elseif rtype == M.T.A and rdlen == 4 then
      rdata = string.format("%d.%d.%d.%d", data:byte(p, p + 3))
    elseif rtype == M.T.TXT then
      rdata = parse_txt(data, p, rdlen)
    else
      rdata = data:sub(p, p + rdlen - 1)
    end
    records[#records + 1] = { name = name, type = rtype, ttl = ttl, data = rdata }
    pos = p + rdlen
  end
  return { id = id, records = records }
end

function M.parse(data)
  local ok, msg = pcall(parse, data)
  if not ok then return nil, tostring(msg) end
  return msg
end

local function lower(s) return s and s:lower() end

function M.services(msg)
  local srv, txt, a = {}, {}, {}
  for _, r in ipairs(msg.records) do
    if r.type == M.T.SRV then srv[lower(r.name)] = r.data
    elseif r.type == M.T.TXT then txt[lower(r.name)] = r.data
    elseif r.type == M.T.A then a[lower(r.name)] = r.data end
  end
  local out, suffix = {}, "." .. M.SERVICE
  for _, r in ipairs(msg.records) do
    if r.type == M.T.PTR and lower(r.name) == lower(M.SERVICE) then
      local full = r.data
      local s = srv[lower(full)]
      local entry = {
        name = full:sub(-#suffix):lower() == suffix:lower() and full:sub(1, -#suffix - 1) or full,
        full_name = full,
        txt = txt[lower(full)] or {},
      }
      if s then
        entry.port = s.port
        entry.host = s.target
        entry.ip = a[lower(s.target)]
      end
      out[#out + 1] = entry
    end
  end
  return out
end

return M
