local t = require("lib.t")
local sha512 = require("crypto.sha512")
local H = t.unhex

t.test("SHA-512 'abc' (FIPS 180-2)", function()
  t.eq(sha512.digest("abc"), H"ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
end)

t.test("SHA-512 empty string", function()
  t.eq(sha512.digest(""), H"cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
end)

t.test("SHA-512 1000 x 'a' (Python hashlib)", function()
  t.eq(sha512.digest(("a"):rep(1000)), H"67ba5535a46e3f86dbfbed8cbbaf0125c76ed549ff8b0b9e03e0c88cf90fa634fa7b12b47d77b694de488ace8d9a65967dc96df599727d3292a8d9d447709c97")
end)

t.test("HMAC-SHA-512 RFC 4231 case 1", function()
  t.eq(sha512.hmac(("\x0b"):rep(20), "Hi There"),
    H"87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cdedaa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854")
end)

t.test("HMAC-SHA-512 RFC 4231 case 2", function()
  t.eq(sha512.hmac("Jefe", "what do ya want for nothing?"),
    H"164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737")
end)

t.test("HMAC-SHA-512 RFC 4231 case 6 (131-byte key)", function()
  t.eq(sha512.hmac(("\xaa"):rep(131), "Test Using Larger Than Block-Size Key - Hash Key First"),
    H"80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598")
end)
