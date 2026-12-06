#!/bin/sh
# Build dist/core-check.lua, a single script to paste into a Q-SYS Control Script.
set -e
cd "$(dirname "$0")/.."
mkdir -p dist
lua5.3 tools/bundle.lua dist/core-check.lua tools/core_check.lua \
  vendor.plc.sha2=src/vendor/plc/sha2.lua \
  vendor.plc.chacha20=src/vendor/plc/chacha20.lua \
  vendor.plc.poly1305=src/vendor/plc/poly1305.lua \
  vendor.plc.aead_chacha_poly=src/vendor/plc/aead_chacha_poly.lua \
  sched=src/sched.lua \
  crypto.fe25519_mul=src/crypto/fe25519_mul.lua \
  crypto.fe25519=src/crypto/fe25519.lua \
  crypto.sha512=src/crypto/sha512.lua \
  crypto.hkdf=src/crypto/hkdf.lua \
  crypto.aead=src/crypto/aead.lua \
  crypto.x25519=src/crypto/x25519.lua \
  crypto.ed25519=src/crypto/ed25519.lua \
  crypto.bigint=src/crypto/bigint.lua \
  crypto.srp=src/crypto/srp.lua \
  codec.opack=src/codec/opack.lua \
  vectors.srp=tests/vectors/srp.lua \
  vectors.opack=tests/vectors/opack.lua
