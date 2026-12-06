# Third-party code and references

## Included in this plugin

- **plc (Pure Lua Crypto)** by Phil Leblanc and Pierre Chapuis, MIT license,
  https://github.com/philanc/plc (commit 9efed41). Files in `src/vendor/plc/`:
  `sha2.lua`, `chacha20.lua`, `poly1305.lua`, `aead_chacha_poly.lua`,
  `ec25519.lua`. License: `src/vendor/plc/LICENSE`. `ec25519.lua` itself is a
  port of TweetNaCl.
- **TweetNaCl** by Daniel J. Bernstein, Bernard van Gastel, Wesley Janssen,
  Tanja Lange, Peter Schwabe and Sjaak Smetsers, public domain,
  https://tweetnacl.cr.yp.to/. `src/crypto/ed25519.lua` is a Lua port of its
  Ed25519 signing code.

## Used as a reference only (no code copied into the plugin)

- **pyatv** by Pierre Ståhl, MIT license, https://github.com/postlund/pyatv.
  The Companion protocol behaviour, OPACK and TLV8 formats and the test
  vectors in `tests/vectors/` come from pyatv 0.18.0.
- **srptools** by Igor Starikov, MIT license, https://github.com/idlesign/srptools.
  The SRP vectors come from srptools 1.0.1, the version pyatv uses.
