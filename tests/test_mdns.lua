local t = require("lib.t")
local mdns = require("net.mdns")
local vectors = dofile("tests/vectors/mdns.lua")
local H = t.unhex

local function same_services(got, want)
  t.eq(#got, #want, "service count")
  for i, w in ipairs(want) do
    local g = got[i]
    t.eq(g.name, w.name, "name")
    t.eq(g.port, w.port, "port " .. w.name)
    t.eq(g.host, w.host, "host " .. w.name)
    t.eq(g.ip, w.ip, "ip " .. w.name)
    for k, v in pairs(w.txt or {}) do t.eq(g.txt[k], v, "txt " .. k) end
  end
end

for i, v in ipairs(vectors) do
  if v.kind == "query" then
    t.test("query matches dnslib", function()
      t.eq(mdns.query(v.id, { mdns.SERVICE }), H(v.packed))
    end)
  else
    t.test("dnslib response " .. i .. " gives the expected services", function()
      local msg, err = mdns.parse(H(v.packed))
      t.ok(msg, err)
      same_services(mdns.services(msg), v.services_lua)
    end)
  end
end

t.test("record fields of a response", function()
  local msg = mdns.parse(H(vectors[2].packed))
  local by_type = {}
  for _, r in ipairs(msg.records) do by_type[r.type] = r end
  t.eq(by_type[mdns.T.PTR].data, "Living Room._companion-link._tcp.local")
  t.eq(by_type[mdns.T.SRV].data.port, 49153)
  t.eq(by_type[mdns.T.SRV].data.target, "Living-Room.local")
  t.eq(by_type[mdns.T.A].data, "10.0.5.118")
end)

local bad = {
  { "truncated header", "\0\0\132\0\0\0" },
  { "truncated record", H(vectors[2].packed):sub(1, 60) },
  { "pointer loop", "\0\0\132\0\0\0\0\1\0\0\0\0\192\12\0\12\0\1\0\0\0\0\0\0" },
  { "pointer past the end", "\0\0\132\0\0\0\0\1\0\0\0\0\192\250\0\12\0\1\0\0\0\0\0\0" },
}
for _, case in ipairs(bad) do
  t.test("parse rejects " .. case[1], function()
    local msg, err = mdns.parse(case[2])
    t.eq(msg, nil); t.ok(type(err) == "string")
  end)
end

t.test("query can ask for other record types", function()
  local q = mdns.query(1, { "Den._companion-link._tcp.local" }, mdns.T.SRV)
  t.eq(q:sub(-4), "\0\33\0\1")
end)
