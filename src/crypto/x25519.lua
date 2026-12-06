-- X25519 key agreement (RFC 7748). Keys are 32-byte strings; private keys
-- are clamped internally.
--
--   x25519.public_key(private)       -> 32 bytes
--   x25519.shared(private, peer_pub) -> 32 bytes

local ec25519 = require("vendor.plc.ec25519")

local M = {}

function M.public_key(private)
  assert(#private == 32, "x25519: private key must be 32 bytes")
  return ec25519.scalarmult(private, ec25519.base)
end

function M.shared(private, peer_public)
  assert(#private == 32, "x25519: private key must be 32 bytes")
  assert(#peer_public == 32, "x25519: public key must be 32 bytes")
  return ec25519.scalarmult(private, peer_public)
end

return M
