# Third-party code and references

## Included in this plugin

- **plc (Pure Lua Crypto)** by Phil Leblanc and Pierre Chapuis, MIT license,
  https://github.com/philanc/plc (commit 9efed41). Files in `src/vendor/plc/`:
  `sha2.lua`, `chacha20.lua`, `poly1305.lua`, `aead_chacha_poly.lua`.
  License: `src/vendor/plc/LICENSE`.
- **TweetNaCl** by Daniel J. Bernstein, Bernard van Gastel, Wesley Janssen,
  Tanja Lange, Peter Schwabe and Sjaak Smetsers, public domain,
  https://tweetnacl.cr.yp.to/. `src/crypto/ed25519.lua` follows its Ed25519
  signing code.
- **ref10** (SUPERCOP) by Daniel J. Bernstein, Niels Duif, Tanja Lange, Peter
  Schwabe and Bo-Yin Yang, public domain. `src/crypto/fe25519.lua` and the
  generated `src/crypto/fe25519_mul.lua` use its radix-2^25.5 field
  representation, carry chain and inversion addition chains.

## Used as a reference only (no code copied into the plugin)

- **pyatv** by Pierre Ståhl, MIT license, https://github.com/postlund/pyatv.
  The Companion protocol behaviour, OPACK and TLV8 formats and the test
  vectors in `tests/vectors/` come from pyatv 0.18.0.
- **srptools** by Igor Starikov, MIT license, https://github.com/idlesign/srptools.
  The SRP vectors come from srptools 1.0.1, the version pyatv uses.
