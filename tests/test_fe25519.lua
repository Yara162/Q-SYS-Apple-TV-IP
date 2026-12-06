local t = require("lib.t")
local fe = require("crypto.fe25519")
local vectors = dofile("tests/vectors/fe25519.lua")
local H = t.unhex

local function load(hex) return fe.frombytes(fe.new(), H(hex)) end

for i, v in ipairs(vectors) do
  t.test("Python field vector " .. i, function()
    local a, b, h = load(v.a), load(v.b), fe.new()
    t.eq(fe.tobytes(a), H(v.a_canon), "canonical a")
    fe.mul(h, a, b); t.eq(fe.tobytes(h), H(v.mul), "mul")
    fe.sq(h, a); t.eq(fe.tobytes(h), H(v.sq), "sq")
    fe.add(h, a, b); t.eq(fe.tobytes(h), H(v.add), "add")
    fe.sub(h, a, b); t.eq(fe.tobytes(h), H(v.sub), "sub")
    fe.invert(h, a); t.eq(fe.tobytes(h), H(v.inv), "invert")
    fe.pow22523(h, a); t.eq(fe.tobytes(h), H(v.pow22523), "pow22523")
  end)
end

t.test("operations may alias their output", function()
  local v = vectors[12]
  local a, b = load(v.a), load(v.b)
  fe.mul(a, a, b); t.eq(fe.tobytes(a), H(v.mul))
  a = load(v.a); fe.sq(a, a); t.eq(fe.tobytes(a), H(v.sq))
  a = load(v.a); fe.sub(a, a, b); t.eq(fe.tobytes(a), H(v.sub))
end)

t.test("long chains of add and sub stay exact", function()
  local v = vectors[15]
  local a, b, h = load(v.a), load(v.b), fe.new()
  fe.copy(h, a)
  for _ = 1, 1000 do fe.add(h, h, b); fe.sub(h, h, b) end
  fe.mul(h, h, b)
  t.eq(fe.tobytes(h), H(v.mul))
end)

t.test("cswap swaps only when b is 1", function()
  local a, b = load(vectors[12].a), load(vectors[13].a)
  local ca, cb = fe.tobytes(a), fe.tobytes(b)
  fe.cswap(a, b, 0); t.eq(fe.tobytes(a), ca)
  fe.cswap(a, b, 1); t.eq(fe.tobytes(a), cb); t.eq(fe.tobytes(b), ca)
end)

t.test("invert fits the Core's execution cap", function()
  local _, slices, largest = t.capped(function()
    local h = fe.new(); fe.invert(h, load(vectors[14].a)); return h
  end)
  t.ok(largest < 150000, "largest slice " .. largest)
  t.ok(slices >= 1)
end)
