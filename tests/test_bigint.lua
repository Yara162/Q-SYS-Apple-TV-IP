local t = require("lib.t")
local bigint = require("crypto.bigint")
local vectors = dofile("tests/vectors/bigint.lua")
local H = t.unhex

-- RFC 5054 3072-bit group prime.
local N = H[[
FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74
020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437
4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED
EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05
98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB
9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B
E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718
3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33
A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7
ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864
D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2
08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF]]

local ctx = bigint.mont(N)
local B = function(h) return bigint.from_bytes(H(h)) end
local hex_of = function(n, len) return t.hex(bigint.to_bytes_padded(n, len)) end

for i, v in ipairs(vectors) do
  t.test(string.format("Python vector %d: %s", i, v.op), function()
    local a, b = B(v.a), B(v.b)
    if v.op == "modmul" then
      t.eq(hex_of(ctx:modmul(a, b), 384), v.r)
    elseif v.op == "modpow" then
      t.eq(hex_of(ctx:modpow(a, b), 384), v.r)
    else
      t.eq(t.hex(bigint.to_bytes(bigint.mul(a, b))), v.r)
    end
  end)
end

t.test("to_bytes strips leading zeros; zero is a single zero byte", function()
  t.eq(bigint.to_bytes(bigint.from_bytes("\0\0\1")), "\1")
  t.eq(bigint.to_bytes(bigint.from_bytes("")), "\0")
  t.eq(bigint.to_bytes(bigint.from_bytes("\0\0\0\0")), "\0")
  t.eq(bigint.to_bytes(bigint.from_bytes(H"0102030405060708")), H"0102030405060708")
end)

t.test("to_bytes_padded pads on the left", function()
  t.eq(bigint.to_bytes_padded(bigint.from_bytes("\1\2"), 4), "\0\0\1\2")
end)

t.test("add carries across a limb boundary", function()
  t.eq(bigint.to_bytes(bigint.add(B"ffffff", B"01")), H"01000000")
  t.eq(bigint.to_bytes(bigint.add(B"ffffffffffff", B"ffffffffffff")), H"01fffffffffffe")
end)

t.test("sub borrows across a limb boundary", function()
  t.eq(bigint.to_bytes(bigint.sub(B"01000000", B"01")), H"ffffff")
  t.eq(bigint.to_bytes(bigint.sub(B"05", B"05")), "\0")
end)

t.test("cmp orders values", function()
  t.eq(bigint.cmp(B"01", B"02"), -1)
  t.eq(bigint.cmp(B"02", B"01"), 1)
  t.eq(bigint.cmp(B"0001", B"01"), 0)
  t.eq(bigint.cmp(B"01000000", B"ffffff"), 1)
end)

t.test("modpow calls step and handles exponent 0 and 1", function()
  local calls = 0
  local base = B"05"
  t.eq(bigint.to_bytes(ctx:modpow(base, B"00")), "\1")
  t.eq(bigint.to_bytes(ctx:modpow(base, B"01")), "\5")
  ctx:modpow(base, B(("ff"):rep(32)), function() calls = calls + 1 end)
  t.ok(calls >= 3, "step called " .. calls .. " times")
end)

t.test("modmul with small operands", function()
  t.eq(bigint.to_bytes(ctx:modmul(B"07", B"06")), H"2a")
end)

t.test("Montgomery setup and modpow fit the Core's execution cap", function()
  local c2, s1, l1 = t.capped(bigint.mont, N)
  local v = vectors[13]
  local r, s2, l2 = t.capped(function() return c2:modpow(B(v.a), B(v.b)) end)
  t.eq(hex_of(r, 384), v.r)
  t.ok(l1 < 150000 and l2 < 150000, "largest slices " .. l1 .. ", " .. l2)
end)
