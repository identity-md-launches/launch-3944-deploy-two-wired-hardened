# Master Scoreboard and CASPr Guild

Contracts-only Sepolia project for mathematical game score receipts and collectable badges.
All mints cost **0 ETH**, excluding network gas. No ERC-20, liquidity pool, Safe, upgrade proxy,
payment handling, or administrative override is included.

This repository upgrades the two supplied projects into one wired deployment. It contains source,
vendored dependencies, tests, and a keyless deployment rehearsal. It does **not** claim an on-chain
deployment: the IdentityMD launch service deploys accepted bytecode and publishes confirmed addresses.

## Fixed launch parameters

| Parameter | Value |
| --- | --- |
| Network | Sepolia, chain ID `11155111` |
| Direct score / collection authority | `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |
| Guild IMD_EXCLUSIVE authority | Same address |
| Scoreboard ERC-721 | `MasterScoreboardHook`: Master Scoreboard Counter / `MCOUNT` |
| Scoreboard maximum supply | 100,000 receipts; starts at zero |
| Guild ERC-721 | `GuildCaspr12K`: CASPr Guild Badges / `CASPR` |
| Guild maximum supply | 12,000, split into four independent caps of 3,000 |
| Mint price | 0 ETH; all mint entrypoints are nonpayable |
| Score dimensions | Level 1–6, modeId 1–9, setId 1–43 |
| Evidence pointer | 1–256 **bytes**, signed as `keccak256(bytes(pointer))` |
| Ranking | Best verified score per player; 3,000 seats; earlier best receipt wins ties |
| Recovery | 2 of 3 guardians, two-day delay, seven-day execution window after readiness |
| Guardian approval | Counts for seven days from the moment it is given, then lapses |
| Recovery cutoff | Global highest minted Guild token ID when quorum schedules recovery |
| Compiler | Solidity 0.8.26, Cancun, optimizer 200 runs, via IR, metadata hash disabled |

## Build and check offline

All Solidity dependencies are ordinary files under `lib/`; no submodules or package installs are
needed. Foundry and the pinned compiler are supplied by the execution environment.

```sh
forge build
FOUNDRY_FUZZ_SEED=0x4914f62d0550cfb3dab9409292b6f808a02fd6a73824f047f3fa92bea512b875 forge test
forge fmt --check
```

Tests do not read or set environment variables, use RPC forks, broadcast, or run external programs.
The only filesystem permission is read access to `test/fixtures`, used to compare every CASPr
coordinate against the original JSON. `test/scratch` is git-ignored working space and is not needed to
build or test; a test placed there is compiled and run like any other. `forge fmt` skips `lib/`, so the
vendored dependencies stay byte-identical to the snapshot recorded in `docs/vendor-sha256.txt`.
The large local gas limit permits full-supply tests to batch many independent user transactions;
it does not change deployed code or the network's transaction gas limit.

## Deployment handoff

`script/DeploySepolia.s.sol:DeploySepolia.run()` creates the following in order, rejecting any chain
other than Sepolia. It neither reads keys nor calls broadcast cheatcodes.

| Named application | Constructor arguments |
| --- | --- |
| `MockArtRung` | None |
| `MockSoundRung` | None |
| `MasterScoreboardHook` | The deployed `MockArtRung` and `MockSoundRung` addresses |
| `GuildCaspr12K` | The deployed **MasterScoreboardHook** address and the fixed authority above |

The hook creates `MasterCountNFT(address(this))` internally. As in the original project,
`MasterCountNFT` is the hook-only sequence counter; the actual MCOUNT ERC-721 tokens are on
`MasterScoreboardHook`. Do not deploy a separate counter or substitute a mock scoreboard for the
Guild's immutable hook. There are four named applications and five runtime contracts in this
deployment. This scoreboard is not a Uniswap hook.

The two sources are the free-mint Sepolia exercise collections Mock Plane Art / MART and Mock Plane
Sound / MSOUND. They start empty, are registered by the hook's constructor, and do not grant source
NFTs to any guessed recipient. Anyone can call their `mint()`, any number of times, for gas only.
Unlike the original project's mocks they have **no supply limit**: a 3,500 limit on an open mint let
one caller take every source of both collections and close score minting, and with it the
GAME_LEADERS cohort, to every other wallet. A source token alone grants nothing. Each receipt still
needs the direct authority's certificate for that player and that source token, each source token
is redeemable once, and the hook's counter enforces the 100,000 receipt cap whichever collections
the receipts draw on. These mocks provide testing provenance, not proof of independent artistic
work or identity. No audio is embedded or generated.

Constructors accept static arguments only. Dependency code and ERC-721 ownership are checked at
redemption, so factory deployment also works when referenced addresses are predicted but not yet
populated. Every authority is explicit or fixed in bytecode; the deployment factory receives no
administrative role. The launch stage owns its manifest; this repository intentionally supplies
no `launch.json` and no invented deployment addresses.

## Score minting

The authority verifies the game and evidence off chain, then issues a version-2 EIP-712 certificate
using secp256k1 ECDSA and Keccak-256. Exact fields and domain are in [SIGNING.md](docs/SIGNING.md).
The source NFT must already belong to the player.

* **One transaction:** the player calls `scoreboardMintWithSig(authorization, pointer, certificate)`.
* **Two transactions:** anyone relays `attestScore(authorization, certificate)`, then the player calls
  `scoreboardMint(authorization, pointer)` before the same signed deadline.

Both paths mint one receipt to the player, leave the source NFT in place, and record level, score,
mode, set, replay hash, exact pointer, and source provenance. A source `(collection, tokenId)` and
replay hash can each be used once globally. An arbitrary nonce can be used once per player; nonce
order is irrelevant. Failed transactions consume nothing. Copying a certificate cannot redirect
its mint. A token approval is not source ownership.

Ranking follows the original highest composite score across all levels, modes and sets; mode and
set are recorded, not separate leaderboards. Zero is a valid certified score and can fill a vacant
seat. At capacity a new player must strictly beat the weakest leader. Receipt transfers preserve
the original player's score and qualification. The Guild checks current qualification at the time
of its GAME_LEADERS mint. Already-minted Guild badges are not revoked by later rank changes.

The old unsigned-pointer mint and attestation ABI is deliberately removed. Version-1 certificates
cannot authorize a version-2 action. These are new immutable deployments, not proxy upgrades or
an automatic migration of old collections.

## Guild behavior and preserved interfaces

The four cohorts retain their existing behavior:

| Cohort | Mint condition |
| --- | --- |
| 0 IMD_EXCLUSIVE | Fixed authority calls `mintImdExclusive(to)` |
| 1 PROOF_HOUSE | Anyone calls `mintProofHouse()`; repeat mints allowed up to the cohort cap |
| 2 GAME_LEADERS | Current qualification on the real hook; one mint per player address |
| 3 ATPROTO_BRIDGE | Caller supplies an unused `did:plc:` plus 24 lowercase base32 characters |

DID bindings are holder assertions, not authentication of a PLC account. A binding is also
exclusive and first come, first served, exactly as in the original Guild: `did:plc` identifiers are
public, so anyone can bind a DID they do not control, and while that badge keeps it every other
`mintAtprotoBridge` or `bindAtDid` with the same DID reverts with `DidInUse`. Nobody, including the
authority, can move or clear another holder's binding. `tokenIdOfDid`, `atDidOf` and the metadata
therefore say only which badge claimed a DID first; applications must verify control of the DID
off chain before relying on them. A normal transfer to a
different wallet clears its DID; recovery preserves it. The holder can rebind or change its tile
label. Badges start unlocked, support ERC-721 approvals and transfers, and can be holder-locked
or locked to an external badge anchor. Locked badges cannot transfer through ordinary ERC-721
paths. Only the holder may unlock. An external unlock also requires the chosen anchor's
`IExternalBadgeAnchor.canUnlock(address collection,uint256 tokenId,address caller)` to return true.
A failed, malicious or permanently refusing anchor can leave a badge locked indefinitely.

`activeWeightWad` is a dimensionless mathematical badge weight. The IMD cohort shares a 200-bps
bucket; the other cohorts share a 9,800-bps bucket across their combined locked counts. Unlocked
badges have zero active weight. Integer division rounds down. These numbers provide no financial
rights or payments.

All **15 required read-only functions** retain their ABI and behavior:

`COHORT_CAP()`, `IMD_BUCKET_BPS()`, `CORE_BUCKET_BPS()`, `totalSupply()`,
`cohortMinted(uint8)`, `cohortLockedCount(uint8)`, `ownerOf(uint256)`, `cohortOf(uint256)`,
`casprFaceOf(uint256)`, `lockStateOf(uint256)`, `locked(uint256)`, `activeWeightWad(uint256)`,
`atDidOf(uint256)`, `tileLabelOf(uint256)`, `stackedAvatarHash(uint256[])`.

ERC-165, ERC-721 metadata, ERC-4906 and ERC-5192 support, existing recovery views, and the anchor
interface remain. `recoveryBounds(wallet)` additionally exposes expiry and the token-ID cutoff
without changing the two return values of `recoveryOf(wallet)`.

The original `test/fixtures/CASPr.shape.json` is retained byte for byte. Its nine faces have six
vertices each, with four integer coefficients per vertex: **54 four-tuples / 216 integers**.
The geometry, names and ordering are unchanged. `tokenURI` renders one hexagon per token in
on-chain base64 JSON/SVG. The exact tuples are included in the SVG's `data-tuples` attribute;
only the drawing projection is rounded. Face assignment remains `(tokenId - 1) % 9`.

## Hardened social recovery

A wallet chooses three distinct, nonzero guardians excluding itself. Two distinct approvals for
one different nonzero destination schedule recovery. At quorum the contract stores `readyAt =
block.timestamp + 2 days` and `maxTokenId = totalSupply`.

An approval that has not reached a quorum is time-bounded too. It counts from its own timestamp
through `+ 7 days` (`RECOVERY_WINDOW`), inclusive; one second later it no longer counts towards a
quorum, so one old vote can never combine with a single new one. The two approvals must therefore
fall within seven days of each other. A guardian whose approval lapsed may give it again, for the
same destination or another. `recoveryApprovalOf(wallet, guardian)` returns only an approval the
next vote would count: zero once it has lapsed, and zero for every vote of an epoch whose schedule
has expired.

Only that destination can execute. Both `executeBadgeRecovery` and `executeBadgeRecoveryBatch`
require `readyAt <= block.timestamp <= readyAt + 7 days`. One second later both revert with
`RecoveryExpired(expiresAt)`. Every listed ID must be at or below the scheduling snapshot or the
whole transaction reverts with `TokenAfterRecoverySnapshot(tokenId,maxTokenId)`. Empty lists,
duplicates, and tokens not currently owned by the original wallet are also rejected atomically.

A batch preserves the schedule, snapshot and expiry. Final execution advances the original
wallet's epoch and ends the schedule. Neither extends the window or authorizes later mints.
The snapshot is a **global mint-ID cutoff, not an ownership inventory**: an older token transferred
into the original wallet later can still be recovered during the window. The current-owner check
always applies. Recovery keeps locks, anchors, weight counts, DID and label, and clears token-level
approvals. Account-wide operator approvals stay attached to their original accounts.

The original wallet can cancel or reset its guardians to invalidate all outstanding votes and
schedules. Two fresh votes for a different destination can replace a live schedule with a fresh
delay and snapshot. After expiry, the first guardian vote starts a new epoch and discards all old
votes; a second fresh vote is required even to use the same destination again. There is no
permissionless cleanup requirement. Expired details remain readable until reset or cancelled.

## After launch

No owner-settable values or initialization calls are pending. The launch service must publish and
verify the four application addresses and the internally created counter, check the chain and
authority, and confirm the Guild's `scoreboardHook()` points to the real hook.

The direct-key operator is responsible for independent replay verification, selecting the exact
pointer and dimensions, issuing unique player nonces and practical deadlines, and retaining the
evidence behind pointers. Membership certificates permanently add ERC-721 collections; there is
no removal or signer rotation. A compromised authority can certify false scores or untrustworthy
sources. Loss of that key prevents new certificates; no factory or administrator can replace it.

Holders are responsible for their chosen anchors and guardians, monitoring schedules during the
two-day delay, and submitting all intended batches within the seven-day execution window.
Guardians must give their two approvals within seven days of each other. Two
colluding guardians can move eligible badges after the delay if the holder does not cancel.
The authority must ensure `mintImdExclusive` recipients can manage ERC-721 tokens: the preserved
Guild mint/recovery paths do not invoke receiver callbacks. Other recipients should initiate their
own mints/recoveries from compatible wallets.

See [SECURITY.md](docs/SECURITY.md) for the local review scope and tests, and
[PROVENANCE.md](docs/PROVENANCE.md) for imported sources and licenses. Local tests are not an
independent audit; final source review and network deployment verification belong to the launch stage.

Compiler-exported ABIs are in [docs/abi](docs/abi), including both collections, the counter, the two
source collections, and the preserved external-anchor interface.
The completed local checks and bytecode sizes are recorded in [VALIDATION.md](docs/VALIDATION.md).
