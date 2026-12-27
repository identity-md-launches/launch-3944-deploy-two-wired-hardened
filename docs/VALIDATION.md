# Local validation record

Validated on 2026-12-27 with Foundry 1.9.0 and the pinned Solidity 0.8.26 compiler.
Optimizer: 200 runs; via IR; Cancun; bytecode metadata hash disabled.

* `forge build`: passed. Build lints are discussed in SECURITY.md.
* `forge test`: 255 passed, 0 failed, 0 skipped across 26 suites.
* Fuzz seed: `0x4914f62d0550cfb3dab9409292b6f808a02fd6a73824f047f3fa92bea512b875`.
* Default fuzz runs: 256. Imported property tests retain their explicit 512/1,000-run overrides.
* Wired invariants: 64 runs, 64 calls per run, 4,096 total actions, no unexpected reverts.
  Foundry groups the two invariant assertions as one suite result.
* `forge fmt --check`: passed.
* `sha256sum -c docs/vendor-sha256.txt`: all 59 dependency files passed.
* Compared the compiled Guild ABI with the upstream snapshot: all 15 required view signatures,
  argument/return types, names and mutability unchanged. Anchor interface and CASPr fixture were
  also compared byte for byte with that snapshot.
* The exact fixture SHA-256 is enforced again by tests. Every one of its 216 coordinates is checked.
* All application ABIs are nonpayable; creation and runtime bytecode have no library link references.
* Factory and script deployment tests check real-hook wiring and the fixed launch authorities.
  Their runtime scanner uses the same reachable-opcode rule as the supplied protected floor.

## Bytecode sizes

| Contract | Runtime bytes | Creation bytes, excluding arguments |
| --- | ---: | ---: |
| `MasterScoreboardHook` | 12,841 | 15,043 |
| `GuildCaspr12K` | 18,945 | 19,920 |
| `MasterCountNFT` | 359 | 512 |
| `MockArtRung` | 3,413 | 4,205 |
| `MockSoundRung` | 3,413 | 4,209 |

Runtime limit: 24,576 bytes. Init-code limit including constructor arguments: 49,152 bytes.
These applications have zero, one or two static-word arguments and fit both bounds. The counter is
created internally by the hook. Application ABIs are exported under `docs/abi/`.

Tests require no network, private credentials or environment reads. This record reports local
checks only: it is not an independent audit, a live network verification, or a claim that deployment
transactions were broadcast. The launch service supplies those subsequent steps.
