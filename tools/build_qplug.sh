#!/bin/sh
# Build dist/AppleTV-IP.qplug: the plugin definition, then the runtime
# modules bundled inside `if Controls then ... end`.
set -e
cd "$(dirname "$0")/.."
mkdir -p dist
TMP=$(mktemp)
lua5.3 tools/bundle.lua "$TMP" src/plugin/main.lua \
  task=src/task.lua \
  runtime.random=src/runtime/random.lua \
  runtime.worker=src/runtime/worker.lua \
  vendor.plc.sha2=src/vendor/plc/sha2.lua \
  vendor.plc.chacha20=src/vendor/plc/chacha20.lua \
  vendor.plc.poly1305=src/vendor/plc/poly1305.lua \
  vendor.plc.aead_chacha_poly=src/vendor/plc/aead_chacha_poly.lua \
  crypto.sha512=src/crypto/sha512.lua \
  crypto.hkdf=src/crypto/hkdf.lua \
  crypto.aead=src/crypto/aead.lua \
  crypto.fe25519_mul=src/crypto/fe25519_mul.lua \
  crypto.fe25519=src/crypto/fe25519.lua \
  crypto.x25519=src/crypto/x25519.lua \
  crypto.ed25519=src/crypto/ed25519.lua \
  crypto.bigint=src/crypto/bigint.lua \
  crypto.srp=src/crypto/srp.lua \
  codec.tlv8=src/codec/tlv8.lua \
  codec.opack=src/codec/opack.lua \
  codec.frame=src/codec/frame.lua \
  net.mdns=src/net/mdns.lua \
  companion.credentials=src/companion/credentials.lua \
  companion.pairing=src/companion/pairing.lua \
  companion.session=src/companion/session.lua \
  plugin.controller=src/plugin/controller.lua > /dev/null
{
  cat src/plugin/definition.lua
  echo ""
  echo "if Controls then"
  cat "$TMP"
  echo "end"
} > dist/AppleTV-IP.qplug
rm -f "$TMP"
echo "wrote dist/AppleTV-IP.qplug ($(wc -c < dist/AppleTV-IP.qplug) bytes)"
