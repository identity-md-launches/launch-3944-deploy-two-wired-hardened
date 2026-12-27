# Source provenance

The source projects were read as implementation data and compatibility references. Their
deployment instructions, old addresses and manifests are not carried into this launch.

| Input | Snapshot |
| --- | --- |
| [Original scoreboard project](https://github.com/identity-md-launches/launch-3929-build-test-foundry-unit) | `91d9c9b9fcc8f605d5b9983b952fd8b137f6ec14` |
| [Original Guild project](https://github.com/identity-md-launches/launch-3932-deploy-goal-s-two-contracts) | `1623458e7755379d6fc2f36da598a49046133fba` |

From the scoreboard project: `MasterCountNFT` and `TopScorers` retain their behavior. The two
`MockRung` sources keep their names, symbols, open free `mint()` and sequential ids, but the
original 3,500-per-collection limit (`MOCK_SUPPLY_LIMIT`, `MockSupplyExhausted`) is removed, because
it let one caller close both registered sources to everyone else. `HouseCollections` and `MasterScoreboardHook` are upgraded to the version-2,
pointer-bound signed authorization and atomic mint flow. The old deployment rehearsal's signing
key and test hook are not part of the new deployment script.

From the Guild project: `GuildCaspr12K`, `CasprFaces`, interfaces, fixture, and Guild tests form the
baseline. Recovery now has expiry, the scheduling snapshot and seven-day guardian approvals; tests
expecting the old indefinite schedule or an indefinitely standing approval have been updated. Isolated Guild unit tests use a test-only `QualificationStub` under
`test/helpers`; production sources and the deployment script do not import it. The new integration,
callback, ranking, and stateful invariant tests connect Guild to the full scoreboard implementation.

## Geometry

The fixture `test/fixtures/CASPr.shape.json` is byte-identical to the supplied Guild repository:

```text
sha256 39255b810b98a6aeeefaf98e51615009606ddd8eaf4fb006da6aa4370b0d38c6
```

Only `faces.<name>.points` defines the nine single hexagons. Child substitutions and larger
boundary polygons in that file are not substituted for these faces. The tests compare all
216 integer coordinates, all face names, projection strings and single-polygon SVG output.

## Dependencies and licenses

* `lib/openzeppelin-contracts`: the 24 Solidity files required transitively by the applications,
  copied from the Guild snapshot above, plus its MIT license. These include its OpenZeppelin
  ERC-721, EIP-712, ECDSA, reentrancy guard and rendering utilities. File headers retain their
  original version/provenance notices.
* `lib/forge-std`: the Guild snapshot's `src/` tree and MIT/Apache-2.0 licenses. Used only by scripts
  and tests, not by application bytecode.
* Application files imported from the two source projects retain their SPDX MIT declarations.
* The provided `eth-security` adapter and its pinned upstream reference were read for local
  security review. They are not runtime dependencies and have not been copied into the project.

No submodules, compiler binaries, network package resolvers, or external linked Solidity libraries
are needed. `vendor-sha256.txt` records every delivered dependency file. From the repository root:

```sh
sha256sum -c docs/vendor-sha256.txt
```

Dependency checksums describe the actual delivered snapshots, rather than relying on a moving
package version or branch name. Dependency files have not been edited: every one is byte-identical
to the Guild snapshot above, where the same checksum list also passes. `foundry.toml` excludes
`lib/**/*.sol` from `forge fmt` so that a formatting pass cannot re-lay-out them.
