# Phases 1–2: Crypto Library and Codecs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Pure-Lua 5.3 modules for every crypto primitive and wire codec the Companion protocol needs, each proven against RFC vectors and vectors generated from pyatv's own Python libraries.

**Architecture:** One Lua module per primitive under `src/`, each returning a table and using only `require` for project dependencies. No Q-SYS globals, except `crypto/sha512.lua`, which uses the Core's native `Crypto` library when it exists and a vendored pure-Lua SHA-512 otherwise. Tests run on plain `lua5.3` through a tiny runner. A Python script generates the cross-check vectors, and its output is committed so the tests need no Python.

**Tech Stack:** Lua 5.3 (`string.pack`, 64-bit integers, bitwise ops); vendored MIT code from philanc/plc (sha2, chacha20, poly1305, aead_chacha_poly, ec25519); Ed25519 ported from TweetNaCl (public domain); Python 3 with `cryptography`, `srptools<2` and `pyatv==0.18.0` for vectors only.

**Spec:** `docs/BUILD_PLAN.md`, sections "Crypto layer", "Pair-setup and pair-verify", "Encrypted session and commands", "Plugin architecture", and phases 1–2 of "Build phases".

## Global Constraints

- Lua 5.3 only. No C modules, no LuaJIT features, no `require` of anything outside `src/`.
- Every byte string is a Lua string. Multi-byte integers on the wire are as stated per task; never assume host endianness, use `string.pack`/`string.unpack`.
- Modules in `src/crypto/` and `src/codec/` must not touch Q-SYS globals. The one exception is `src/crypto/sha512.lua` reading the global `Crypto` if present.
- Decoders never throw on bad input. They return `nil, "<reason>"`.
- Vendored files keep their license header. `src/vendor/plc/LICENSE` is the plc MIT license, and `NOTICE.md` credits plc, TweetNaCl, pyatv (reference only) and srptools (reference only).
- One command runs everything: `lua5.3 tests/run.lua`, which exits non-zero on any failure.
- Byte-exact compatibility target is **pyatv 0.18.0 with srptools 1.0.1**. That combination is known to pair with real Apple TVs.

## Review Focus

1. **TCP delivers data in arbitrary pieces.** The frame reader must give identical frames whether bytes arrive one at a time, all at once, or several frames in one chunk (Task 10).
2. **SRP values with leading zero bytes.** srptools hashes A, B, S and H(N)⊕H(g) as minimal-length big-endian. Vectors must include a case where S has a leading zero byte, because that is where a padded implementation silently diverges about 1 time in 256 (Task 7).
3. **Tampered or truncated ciphertext.** AEAD open must return `nil` for a flipped ciphertext bit, a flipped tag bit, a changed AAD, or input shorter than 16 bytes. It must never return garbage plaintext (Task 3).
4. **Malformed input to decoders.** TLV8, OPACK and the frame reader must return `nil, err` on truncated or unknown input, never throw or loop (Tasks 8–10).
5. **Length boundaries.** TLV8 at 0, 255, 256 and 384 bytes; OPACK strings and bytes at 32/33 and 255/256 bytes; OPACK containers at 14/15 items, where the endless form starts (Tasks 8–9).

---

## File Structure

```
src/crypto/sha512.lua      SHA-512 + HMAC-SHA512 (native Crypto if present, else vendored)
src/crypto/hkdf.lua        HKDF-SHA512 (RFC 5869)
src/crypto/aead.lua        ChaCha20-Poly1305 seal/open + Companion nonce helpers
src/crypto/x25519.lua      X25519 key agreement
src/crypto/ed25519.lua     Ed25519 keygen/sign/verify (TweetNaCl port on plc field math)
src/crypto/bigint.lua      Fixed 3072-bit Montgomery arithmetic for SRP
src/crypto/srp.lua         SRP-6a client, 3072-bit group, SHA-512, srptools-compatible
src/codec/tlv8.lua         TLV8 encode/decode with >255-byte splitting
src/codec/opack.lua        OPACK encode/decode, pyatv-compatible
src/codec/frame.lua        Companion frame header + streaming reader
src/vendor/plc/*.lua       Vendored plc files + LICENSE
tests/run.lua              Runner: sets package.path, runs tests/test_*.lua
tests/lib/t.lua            Assertion helpers
tests/test_<module>.lua    One per module
tests/vectors/<module>.lua Generated vectors (committed)
tests/bench.lua            Timing of each primitive
tools/gen_vectors.py       Generates tests/vectors/*.lua
NOTICE.md                  Third-party credits
```

---

### Task 1: Test harness, vendored plc, SHA-512 and HMAC

**Files:**
- Create: `tests/run.lua`, `tests/lib/t.lua`, `src/vendor/plc/{sha2,chacha20,poly1305,aead_chacha_poly,ec25519}.lua`, `src/vendor/plc/LICENSE`, `src/crypto/sha512.lua`, `tests/test_sha512.lua`, `NOTICE.md`

**Interfaces:**
- Produces: `t.eq(actual, expected, label)`, `t.hex(bytes) -> string`, `t.unhex(string) -> bytes`, `t.test(name, fn)`; `sha512.digest(msg) -> 64 bytes`; `sha512.hmac(key, msg) -> 64 bytes`; `sha512.native -> boolean`.
- Vendored modules are required as `vendor.plc.<name>`. Rewrite their internal `require "plc.x"` to `require "vendor.plc.x"`; that is the only edit, noted at the top of each file. Read every vendored file in full before committing it.

- [ ] **Step 1:** Write `tests/run.lua`. It sets `package.path = "src/?.lua;tests/?.lua;" .. package.path`, runs every `tests/test_*.lua` (sorted), prints `ok`/`FAIL` per test with a summary line `N passed, M failed`, and calls `os.exit(1)` if M > 0. Write `tests/lib/t.lua`. `t.eq` compares strings by hex when they differ, so failures print readable hex.
- [ ] **Step 2:** Write `tests/test_sha512.lua`:
  - `digest("abc")` = `ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f`
  - `digest("")` = `cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e`
  - RFC 4231 test cases 1, 2 and 6 for HMAC-SHA-512, including the 131-byte key in case 6
  - a 1,000,000 × `"a"` digest is **not** run (too slow); use a 1,000-byte message cross-checked in Python instead: `hashlib.sha512(b"a"*1000)`
- [ ] **Step 3:** Run `lua5.3 tests/run.lua`. Expected: FAIL, module `crypto.sha512` not found.
- [ ] **Step 4:** Vendor the plc files and write `src/crypto/sha512.lua`. If global `Crypto` exists, use `Crypto.Digest("sha512", msg)` and `Crypto.HMAC("sha512", key, msg)` and set `native = true`. Otherwise use `vendor.plc.sha2.sha512` with a pure-Lua HMAC (RFC 2104, block size 128; hash keys longer than 128 bytes first). The native call signatures are unverified on a Core, so mark them with a `-- CONFIRM ON CORE` comment.
- [ ] **Step 5:** Run `lua5.3 tests/run.lua`. Expected: all sha512 tests pass.
- [ ] **Step 6:** Write `NOTICE.md` and commit: `feat(crypto): test harness, vendored plc, SHA-512/HMAC`.

### Task 2: Vector generator and HKDF-SHA512

**Files:**
- Create: `tools/gen_vectors.py`, `tests/vectors/hkdf.lua`, `src/crypto/hkdf.lua`, `tests/test_hkdf.lua`

**Interfaces:**
- Consumes: `sha512.hmac`.
- Produces: `hkdf.derive(ikm, salt, info, length) -> bytes`; `hkdf.key(salt_str, info_str, secret) -> 32 bytes`, which mirrors pyatv's `hkdf_expand(salt, info, shared_secret)`.

- [ ] **Step 1:** Write `tools/gen_vectors.py`. One function per vector file. Each writes `tests/vectors/<name>.lua` as `return { {field = "hex", ...}, ... }` with a "generated by tools/gen_vectors.py, do not edit" header. Make it deterministic by seeding with fixed byte inputs; never call `os.urandom`. Running it with `python3 tools/gen_vectors.py` regenerates every file. Document the pip requirements (`cryptography`, `srptools<2`, `pyatv==0.18.0`) in its docstring. Add `gen_hkdf()`: use pyatv's `hkdf_expand` on a fixed 32-byte secret for each label pair (`Pair-Setup-Encrypt-Salt/Info`, `Pair-Setup-Controller-Sign-Salt/Info`, `Pair-Setup-Accessory-Sign-Salt/Info`, `Pair-Verify-Encrypt-Salt/Info`, `""`/`ClientEncrypt-main`, `""`/`ServerEncrypt-main`). Also add two raw `cryptography` HKDF-SHA512 cases with lengths 42 and 100.
- [ ] **Step 2:** Install the Python dependencies, run the generator, and check that `tests/vectors/hkdf.lua` exists.
- [ ] **Step 3:** Write `tests/test_hkdf.lua`. Loop over the vectors and assert `hkdf.key(...)` or `hkdf.derive(...)` equals each expected value. Run it. Expected: FAIL, module missing.
- [ ] **Step 4:** Implement `src/crypto/hkdf.lua` (RFC 5869 extract-then-expand; an empty salt means 64 zero bytes; `length` ≤ 255×64, else `error`).
- [ ] **Step 5:** Run the tests. Expected: PASS. Commit: `feat(crypto): HKDF-SHA512 with pyatv label vectors`.

### Task 3: ChaCha20-Poly1305 AEAD and Companion nonces

**Files:**
- Create: `src/crypto/aead.lua`, `tests/test_aead.lua`, `tests/vectors/aead.lua` (add `gen_aead()`)

**Interfaces:**
- Consumes: `vendor.plc.aead_chacha_poly`.
- Produces: `aead.seal(key, nonce12, plaintext, aad) -> ciphertext .. tag16`; `aead.open(key, nonce12, sealed, aad) -> plaintext | nil`; `aead.label_nonce(label8) -> 12 bytes` (`"\0\0\0\0" .. label`, used for `PS-Msg05/06`, `PV-Msg02/03`); `aead.counter_nonce(n) -> 12 bytes` (`string.pack("<I8", n) .. "\0\0\0\0"`, the session-frame nonce). `aad` may be `nil`, which means empty.

- [ ] **Step 1:** Add `gen_aead()`: use pyatv `Chacha20Cipher(k_out, k_in, nonce_length=12)` to encrypt three messages in a row with AAD = a 4-byte header (counters 0, 1, 2), and `Chacha20Cipher8byteNonce` with nonce `b"PS-Msg05"`. Record key, nonce, aad, plaintext and sealed output.
- [ ] **Step 2:** Write the tests:
  - The RFC 8439 §2.8.2 vector. Seal output must equal its ciphertext and tag exactly.
  - Every pyatv vector, through `counter_nonce(0..2)` and `label_nonce("PS-Msg05")`.
  - Open round-trips each one.
  - Open returns `nil` for a flipped ciphertext bit, a flipped tag bit, a different AAD, and a 15-byte input.
  - `counter_nonce(1) == "\1" .. ("\0"):rep(11)`.
- [ ] **Step 3:** Run. Expected: FAIL.
- [ ] **Step 4:** Implement it as a thin wrapper over plc. Split the 12-byte nonce into plc's `constant` (first 4 bytes) and `iv` (last 8). Compare tags byte-for-byte without returning early.
- [ ] **Step 5:** Run. Expected: PASS. Commit: `feat(crypto): ChaCha20-Poly1305 with Companion nonce layouts`.

### Task 4: X25519

**Files:**
- Create: `src/crypto/x25519.lua`, `tests/test_x25519.lua`

**Interfaces:**
- Consumes: `vendor.plc.ec25519`.
- Produces: `x25519.public_key(private32) -> 32 bytes`; `x25519.shared(private32, peer_public32) -> 32 bytes`. Clamping is done internally.

- [ ] **Step 1:** Tests: RFC 7748 §5.2 vectors 1 and 2; the §5.2 iteration test at 1 and 1,000 iterations (`684c5af2...` for 1,000), with the 1,000-iteration case tagged slow and skipped unless `SLOW=1`; the §6.1 Alice/Bob public keys and shared secret.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement on `ec25519.crypto_scalarmult` / `crypto_scalarmult_base`.
- [ ] **Step 4:** Run with `SLOW=1 lua5.3 tests/run.lua`. Expected: PASS. Commit: `feat(crypto): X25519`.

### Task 5: Ed25519

**Files:**
- Modify: `src/vendor/plc/ec25519.lua` (append an `_internal` export table only)
- Create: `src/crypto/ed25519.lua`, `tests/test_ed25519.lua`, `tests/vectors/ed25519.lua` (add `gen_ed25519()`)

**Interfaces:**
- Consumes: `sha512.digest`; from `ec25519._internal`: `gf, car25519, sel25519, pack25519, unpack25519, A, Z, M, S, inv25519`. Export those exact names; add nothing else to the vendored file.
- Produces: `ed25519.public_key(seed32) -> 32 bytes`; `ed25519.sign(seed32, msg) -> 64 bytes`; `ed25519.verify(public32, msg, sig64) -> boolean`.

- [ ] **Step 1:** Add `gen_ed25519()`: `cryptography` Ed25519 with 5 fixed seeds, messages of lengths 0, 1, 64, 200 and 1,000 bytes, recording seed, public key, message and signature.
- [ ] **Step 2:** Tests:
  - RFC 8032 §7.1 tests 1–3: public key, signature and verify.
  - Every generated vector.
  - `verify` returns `false` for a flipped message bit, a flipped signature bit (in R and in S), the wrong public key, a 63-byte signature, and a signature whose S is replaced with S + L (non-canonical).
- [ ] **Step 3:** Run. Expected: FAIL.
- [ ] **Step 4:** Port TweetNaCl's `crypto_sign` path: `D, D2, X, Y, I` constants, `set25519, par25519, neq25519, pow2523, add, cswap, pack, scalarmult, scalarbase, modL, reduce, unpackneg`. Use the plc `gf` representation (16 limbs × 16 bits). Reject S ≥ L in `verify` before any curve maths.
- [ ] **Step 5:** Run. Expected: PASS. Commit: `feat(crypto): Ed25519 (TweetNaCl port)`.

### Task 6: 3072-bit Montgomery bigint

**Files:**
- Create: `src/crypto/bigint.lua`, `tests/test_bigint.lua`, `tests/vectors/bigint.lua` (add `gen_bigint()`)

**Interfaces:**
- Produces: `bigint.from_bytes(be_bytes) -> n`; `bigint.to_bytes(n) -> minimal big-endian bytes` (`"\0"` for zero); `bigint.to_bytes_padded(n, len)`; `bigint.cmp(a, b) -> -1|0|1`; `bigint.add(a, b)`; `bigint.sub(a, b)` (requires a ≥ b); `bigint.mul(a, b)` (plain product, for `u·x`); `bigint.mont(N_bytes) -> ctx`; `ctx:modmul(a, b) -> a·b mod N`; `ctx:modpow(base, exp, step) -> base^exp mod N`. `step`, if given, is called every 32 modular multiplications so SRP can yield. `n` is an opaque little-endian array of 24-bit limbs.

- [ ] **Step 1:** Add `gen_bigint()`. Use N = the RFC 5054 3072-bit prime (`srptools.constants.PRIME_3072`). Generate 10 random-but-seeded `(a, b, a·b mod N)` triples, 5 `(base, exp, base^exp mod N)` triples with 256-, 512- and 1,100-bit exponents,.
- [ ] **Step 2:** Tests: every vector; `modmul`/`modpow` inputs may be ≥ N only if < 2^3072 (callers guarantee < N; no general reduction exists); `to_bytes(from_bytes("\0\0\1")) == "\1"`; `sub` and `add` carry/borrow across limb boundaries (`2^24 - 1 + 1`); `cmp` ordering. Run. Expected: FAIL.
- [ ] **Step 3:** Implement with 24-bit limbs (128 limbs for 3072 bits) and CIOS Montgomery multiplication with R = 2^3072. Compute `n0' = -N⁻¹ mod 2^24` by Newton iteration. Compute R² mod N once per context by doubling with conditional subtraction (no general division needed). `modpow` converts in and out of Montgomery form and uses left-to-right square-and-multiply.
- [ ] **Step 4:** Run. Expected: PASS. Commit: `feat(crypto): Montgomery bigint for SRP`.

### Task 7: SRP-6a client (srptools-compatible)

**Files:**
- Create: `src/crypto/srp.lua`, `tests/test_srp.lua`, `tests/vectors/srp.lua` (add `gen_srp()`)

**Interfaces:**
- Consumes: `bigint`, `sha512.digest`.
- Produces: `srp.client(username, password, a_bytes) -> c`; `c:public_key() -> A` (minimal big-endian bytes, as pyatv sends it); `c:process(B_bytes, salt_bytes, step) -> M1 (64 bytes) | nil, err`, which sets `c.K` (64 bytes); `c:verify_server(M2_bytes) -> boolean`.

These are srptools 1.0.1 semantics. H is SHA-512, and `int` arguments to H are minimal big-endian bytes:
- k = H(N ‖ PAD(g))
- x = H(salt ‖ H(I ":" P)), with salt as the raw bytes received
- u = H(PAD(A) ‖ PAD(B)), with PAD to 384 bytes
- S = (B − k·g^x)^(a + u·x) mod N. Reduce (B − k·v) mod N before exponentiating; add N if B < k·v mod N.
- K = H(S)
- M1 = H(int(H(N)) ⊕ int(H(g)) ‖ int(H(I)) ‖ salt ‖ A ‖ B ‖ K), where A and B are minimal bytes
- M2 = H(A ‖ M1 ‖ K)

- [ ] **Step 1:** Add `gen_srp()`. Using `srptools.SRPContext("Pair-Setup", pin, prime=PRIME_3072, generator=PRIME_3072_GEN, hash_func=hashlib.sha512)`, simulate a server with `SRPServerSession`. Emit transcripts (a, salt, B, A, M1, K, M2) for:
  - three fixed seeds
  - one case searched over seeds so S has a leading zero byte
  - one case searched so H(N)⊕H(g) or A has a leading zero byte, if found within 10,000 tries (else skip with a comment)
- [ ] **Step 2:** Tests: for each transcript, `public_key()`, `process()` → M1, `c.K` and `verify_server(M2)` all match. `verify_server` with a flipped byte returns false. `process` with B = 0 or B ≥ N returns `nil, "invalid B"`. A wrong PIN gives a different M1. Run. Expected: FAIL.
- [ ] **Step 3:** Implement following the semantics above.
- [ ] **Step 4:** Run. Expected: PASS. Commit: `feat(crypto): SRP-6a client matching srptools/pyatv`.

### Task 8: TLV8

**Files:**
- Create: `src/codec/tlv8.lua`, `tests/test_tlv8.lua`, `tests/vectors/tlv8.lua` (add `gen_tlv8()`)

**Interfaces:**
- Produces: `tlv8.encode(items) -> bytes`, where `items` is an array of `{type, value}` encoded in order; `tlv8.decode(bytes) -> {[type] = value} | nil, err`. Repeated tags are concatenated, matching pyatv.
- Also produces the constants `tlv8.T = {method=0, identifier=1, salt=2, public_key=3, proof=4, encrypted_data=5, state=6, error=7, backoff=8, signature=10, name=0x11, flags=0x13}`.

- [ ] **Step 1:** Add `gen_tlv8()` using pyatv `write_tlv` with values of length 1, 255, 256 and 384, plus an M1-style `{0:b"\x00", 6:b"\x01"}`.
- [ ] **Step 2:** Tests:
  - Encode matches every vector.
  - Decode round-trips them.
  - A zero-length value encodes as `tag, 0x00` (pyatv writes nothing here; we deliberately differ) and decodes to `""`.
  - Decode of `"\6"` (truncated header) and `"\6\5ab"` (truncated value) returns `nil, err`.
  - Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: PASS. Commit: `feat(codec): TLV8`.

### Task 9: OPACK

**Files:**
- Create: `src/codec/opack.lua`, `tests/test_opack.lua`, `tests/vectors/opack.lua` (add `gen_opack()`)

**Interfaces:**
- Produces: `opack.encode(value) -> bytes`; `opack.decode(bytes) -> value, rest | nil, err`; constructors and markers `opack.null`, `opack.bytes(s)`, `opack.uuid(s16)`, `opack.array(t)`, `opack.dict()`, `opack.sized(n, size)`, `opack.int(v) -> number`, `opack.kind(v) -> "null"|"bool"|"int"|"float"|"string"|"bytes"|"uuid"|"array"|"dict"`, and `opack.pairs(d)` (iterates keys in insertion order).

Lua representation, pinned because Lua strings and tables are ambiguous:

| OPACK | Lua |
| --- | --- |
| null `0x04` | `opack.null` sentinel |
| true/false | boolean |
| integer | Lua integer. Encode minimal as pyatv does (`<0x28` inline, then `0x30–0x33`); negative integers encode as `0x33` two's-complement uint64. Decode `0x30–0x33` to a plain integer when minimal encoding would reproduce the bytes, else to `opack.sized(v, n)`, so re-encoding is byte-exact. |
| float `0x35/0x36` | Lua float. Always encode `0x36`. |
| string | plain Lua string |
| bytes | `opack.bytes(s)`, a table with field `.data` |
| UUID `0x05` | `opack.uuid(s16)`, with field `.data` |
| time `0x06` | decode as little-endian integer (pyatv does the same) |
| array | `opack.array{...}`. A plain table with keys exactly `1..n` (n ≥ 1) also encodes as an array. |
| dict | `opack.dict()` (ordered, so assignment order is kept). A plain non-array table encodes with keys sorted (strings by byte order, then integers). Decoded dicts are ordered dicts. |

- Encoding matches pyatv's reference scheme exactly: each packed item longer than 1 byte goes into an object list, and a later identical packed item is replaced by `0xA0+i` (i < 0x21) or `0xC1–0xC4` with a little-endian index.
- Decoding supports `0xA0–0xC0` and `0xC1–0xC4` references against values in decode order, following pyatv's `_unpack` list rules (not booleans, null, inline ints, arrays or dicts).
- Containers with ≥ 15 items use count nibble `0xF` and end with `0x03`.

- [ ] **Step 1:** Add `gen_opack()`, which emits pyatv `opack.pack` output for:
  - a `_hidC` request `{"_i":"_hidC","_t":2,"_x":123,"_c":{"_hBtS":1,"_hidC":6}}`
  - a `_launchApp` request
  - the pair-setup M1 `{"_pd": <tlv bytes>, "_pwTy": 1}`
  - strings and bytes of length 32, 33, 255 and 256
  - ints 0x27, 0x28, 0xFF, 0x100, 0xFFFFFFFF, 2^32
  - float 1.5
  - None, True, False
  - a UUID
  - lists and dicts of 14 and 15 items
  - a dict that repeats the same string value twice (exercises references)

  For each case, record `pack(x)` hex and a Lua-literal rendering of `x`, written by hand inside the generator as a `lua` field.
- [ ] **Step 2:** Tests:
  - Encoding each vector's Lua value gives the pyatv bytes.
  - Decoding then re-encoding every vector reproduces the bytes.
  - Decode of `"\x61"` (truncated length), `"\x99"` (unknown tag) and `"\xE1\x41a"` (dict missing value) returns `nil, err`.
  - `opack.decode` returns the unconsumed rest.
  - Run. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run. Expected: PASS. Commit: `feat(codec): OPACK matching pyatv`.

### Task 10: Companion frames

**Files:**
- Create: `src/codec/frame.lua`, `tests/test_frame.lua`

**Interfaces:**
- Produces: `frame.T = {noop=1, ps_start=3, ps_next=4, pv_start=5, pv_next=6, u_opack=7, e_opack=8, p_opack=9}`; `frame.header(type, length) -> 4 bytes` (1-byte type, 3-byte big-endian length; `error` if length > 0xFFFFFF); `frame.reader() -> r`; `r:push(bytes)`; `r:next() -> type, header, payload | nil`. `header` is returned because it is the AAD for decryption. The caller (phase 5) adds 16 to `length` for encrypted frames, as pyatv does.

- [ ] **Step 1:** Tests:
  - `frame.header(8, 0x123456) == "\8\x12\x34\x56"`.
  - Three frames (payload lengths 0, 5 and 300) pushed all at once, one byte at a time, and split at every possible offset all yield identical `(type, header, payload)` sequences, then `nil`.
  - A partial header gives `nil` until completed.
  - Run. Expected: FAIL.
- [ ] **Step 2:** Implement with a buffer string and position. Compact the buffer when it is consumed past half.
- [ ] **Step 3:** Run. Expected: PASS. Commit: `feat(codec): Companion frame header and streaming reader`.

### Task 11: Benchmarks and documentation

**Files:**
- Create: `tests/bench.lua`
- Modify: `docs/BUILD_PLAN.md`, `README.md`

- [ ] **Step 1:** Write `tests/bench.lua`. It times, with `os.clock`: SHA-512 of 1 KB; HKDF key; AEAD seal of 64 B and 1 KB; X25519 shared; Ed25519 sign and verify; SRP `public_key` and `process`; OPACK encode+decode of the `_hidC` message. Print a markdown table. Run it with `lua5.3 tests/bench.lua`.
- [ ] **Step 2:** Update `docs/BUILD_PLAN.md`:
  - Fix the session nonce (counter as little-endian in the **first** 8 bytes, then 4 zero bytes; pyatv `Chacha20Cipher(nonce_length=12)`).
  - Tick the checklist items now confirmed from pyatv 0.18.0 source: frame types, AAD and nonce, session HKDF labels, and HID codes.
  - Add the srptools minimal-bytes SRP semantics.
  - Note that Ed25519 is a TweetNaCl port because plc has none.
  - Note the bigint call (a purpose-built Montgomery module instead of lua-bint).
  - Note that pyatv skips checking the Apple TV's M4 proof and M6 signature, and that we will check both.
  - Add the PC benchmark table as a baseline beside the still-empty Core column.
- [ ] **Step 3:** Add a "Development" section to `README.md` with the test command, the vector regeneration command and the source layout.
- [ ] **Step 4:** Run `SLOW=1 lua5.3 tests/run.lua`. Expected: all pass. Commit: `docs: phase 1-2 results, plan corrections, benchmarks`, then push.
