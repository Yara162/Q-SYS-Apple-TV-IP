# Q-SYS-Apple-TV-IP
A Q-SYS control plugin for Apple TV's over the network.  

See the [build plan](docs/BUILD_PLAN.md) for scope, protocol notes, the crypto layer and the phased roadmap, and the [setup guide](docs/SETUP.md) for commissioning each Apple TV.

## Status

Phases 1 (crypto) and 2 (codecs) are built and tested as plain Lua 5.3 modules. There is no `.qplug` yet: pairing, the session and the plugin UI come in phases 3–7 of the build plan.

## Development

Run every test (needs only Lua 5.3):

```
lua5.3 tests/run.lua           # all tests
lua5.3 tests/run.lua opack     # only files whose name contains "opack"
SLOW=1 lua5.3 tests/run.lua    # include the slow X25519 iteration test
lua5.3 tests/bench.lua         # time each primitive
```

The expected values in `tests/vectors/` come from pyatv's own Python libraries. To regenerate them (needs Python 3 and a virtualenv):

```
pip install cryptography "srptools<2" pyatv==0.18.0
python3 tools/gen_vectors.py
```

To check the code on a real Core, build `dist/core-check.lua` with `tools/build_core_check.sh` (it is also committed). Paste it into a Control Script component and run it: it checks each primitive against a known answer and prints a timing table to the debug output. Run it first under the simulated Core cap with `lua5.3 tools/sim_core.lua dist/core-check.lua`.

The Core stops a script after about 200,000 Lua instructions in one timer callback, so long computations are written as resumable tasks (`src/task.lua`); see "Core execution cap" in the build plan.

Source layout:

| Path | Holds |
| --- | --- |
| `src/crypto/` | SHA-512/HMAC, HKDF, ChaCha20-Poly1305, X25519, Ed25519, big integers, SRP |
| `src/codec/` | TLV8, OPACK, Companion frames |
| `src/vendor/plc/` | Vendored Pure Lua Crypto files (MIT) |
| `tests/` | Test runner, tests, generated vectors, benchmark |
| `tools/` | Vector generator, bundler, Core check |
| `dist/` | Built single-file scripts for the Core |

Third-party credits are in [NOTICE.md](NOTICE.md).
