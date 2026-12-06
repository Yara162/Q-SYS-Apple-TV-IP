local t = require("lib.t")
local hkdf = require("crypto.hkdf")
local vectors = dofile("tests/vectors/hkdf.lua")
local H = t.unhex

for i, v in ipairs(vectors) do
  if v.kind == "key" then
    t.test("pyatv hkdf_expand " .. H(v.info), function()
      t.eq(hkdf.key(H(v.salt), H(v.info), H(v.ikm)), H(v.out))
    end)
  else
    t.test("cryptography HKDF-SHA512 length " .. v.length, function()
      t.eq(hkdf.derive(H(v.ikm), H(v.salt), H(v.info), v.length), H(v.out))
    end)
  end
end

t.test("rejects length > 255 * 64", function()
  t.ok(not pcall(hkdf.derive, "k", "s", "i", 255 * 64 + 1))
end)
