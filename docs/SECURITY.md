# Local security review

This is a local implementation review and test record, not an independent audit or evidence of a
live deployment. The supplied protected constructor/owner floor was inspected. Its execution is
the verifier's responsibility because it receives factory-specific bytecode and address inputs.
`test/deploy/Deployment.t.sol` exercises equivalent constructor/runtime properties locally without
environment variables, including deployment before referenced dependencies have runtime code.

## Authorization and immutable wiring

The launched scoreboard fixes the direct EOA authority in its bytecode. The signer may certify
scores and permanently register source collections, but cannot mint another player's receipt,
advance the counter directly, transfer holders' tokens, rotate its key or alter ranking rules.
Score minting requires the signed player to call and to own the signed source token now.
No operator approval substitutes for ownership.

Guild's immutable authority may mint only the 3,000 IMD_EXCLUSIVE badges. All badge editing,
lock, DID and guardian operations remain holder-controlled. Recovery is the one deliberate lock
bypass and requires the authorized destination, guardian quorum, elapsed delay, unexpired window,
scheduling snapshot and current ownership. Ordinary ERC-721 transfer and approval semantics are
preserved. No contract gives a factory or transaction origin an owner/admin role.

Guild is wired directly to `MasterScoreboardHook.isQualifiedTopScorer`. The counter is created by
that hook and only that hook can increment it. There is no mutable binding step, initializer,
upgrade, delegatecall, selfdestruct, fee collection or payment withdrawal.

## Signatures and replay controls

Both mint entrypoints share validation and settlement. The EIP-712 payload binds all score fields,
the exact evidence-pointer hash, player, source collection and ID, nonce and deadline. Its domain
binds chain ID and hook address. Stored attestations also include the domain, so a chain-ID change
does not make a prior pending attestation usable on the new domain. The independent encoding test
checks the Solidity struct's ABI encoding against separately encoded typed-data fields.

OpenZeppelin ECDSA rejects malformed signatures, noncanonical `s`, invalid `v` and zero recoveries.
The unordered per-player nonce is consumed before receiver interaction. Global replay and source
ledgers provide separate single-use checks. Duplicate valid attestation relays before redemption
are idempotent; a relayer cannot steal or invalidate the player's pending mint. Both a newly
submitted certificate and an already-attested score expire at the signed deadline.

Permanent source-collection membership is an explicit exception to score expiry: its collection
address is its single-use key, and registration cannot be revoked. This retains the original
append-only collection policy. The authority must inspect any collection it admits; ERC-165 is an
interface check, not a proof that a source contract is honest or immutable.

## External calls and rollback

Source ownership/interface calls and Guild qualification/anchor calls use static calls. The
scoreboard updates receipt storage, uniqueness ledgers, ranking and its trusted counter before
the ERC-721 receiver callback. Both mint entrypoints use the same reentrancy guard. A rejected
receiver rolls back every change, including a nested Guild mint. Tests try reentry into both mint
paths with a second valid authorization and verify the returned reentrancy error.

Guild mint and recovery intentionally preserve the original `_mint` / internal-update behavior
without receiver callbacks. Authority-selected recipients must be compatible. Recovery moves only
listed tokens and is all-or-nothing: an invalid tail element also rolls back earlier moves and a
final execution's epoch change. Ordinary safe transfers retain ERC-721 receiver checks.

Minimum-successful-gas tests compare return data and emitted logs against ample-gas executions for
both score paths, attestation, real-hook qualification, and the existing Guild transfer/unlock
paths. These tests use a bounded local binary search, not real-time waits or external RPCs.

## Recovery hardening

Every execution checks the inclusive window `[readyAt, readyAt + 7 days]`. A batch neither refreshes
the timestamp nor updates `maxTokenId`. The cutoff is captured at quorum, not the first vote or the
first execution, and also works for a zero-supply snapshot. Both final and batch execution reject
post-quorum mints. Tests cover mixed valid/invalid lists, the exact expiry second, one second later,
and retries after failure.

A guardian approval is stored with its timestamp and counts towards a quorum only through that
timestamp plus `RECOVERY_WINDOW`, inclusive. A lone approval therefore cannot wait indefinitely for
a second guardian, and a leftover vote for another destination cannot outlive its own seven days
under a live schedule. A lapsed guardian can approve again. `recoveryApprovalOf` applies the same
rule as the write path, and also returns zero for votes of an epoch whose schedule has expired,
which the next vote would discard. `cancelRecovery` still accepts a wallet whose only stored state
is a lapsed approval. Tests cover the exact last counted second, the next second, a three-year-old
vote, re-approval after lapse, and a fuzzed gap between the two votes.

An expired recovery cannot be resurrected by leftover votes: the first post-expiry guardian vote
advances the epoch before recording the vote. Two fresh votes are then needed, followed by the full
delay. A replacement destination similarly needs a fresh quorum. Cancellation and changing
guardians invalidate old schedules and votes. All recovery moves preserve lock state, external
anchor, DID, label and weight counts, and ERC-721 update clears token approvals.

The cutoff intentionally does not snapshot ownership. An older NFT later transferred into the
wallet is eligible while the schedule remains active. A token returned to the original wallet
may be recovered again within that schedule. The holder can cancel; batch recovery is not an
indefinite authorization. These are consequences of the requested mint-ID snapshot model.

## Mathematical and supply properties

The two registered mock sources are open, free and have no supply limit, so no caller can exhaust
them for others; a test mints 3,500 of each from one address and then takes two other players
through source mint, both score paths and the Guild's GAME_LEADERS mint. Holding sources grants
nothing without the authority's certificate for that player and token.

The counter enforces the 100,000 receipt cap and accepts only its immutable hook. The cap boundary
test advances the actual counter under a test impersonation of that hook, rather than issuing
99,999 large evidence records; it then verifies the last real mint and complete rollback of the
next mint. Guild tests mint through all four 3,000-cohort caps and reject further mints.

The top-scorer heap keeps one slot per wallet and the earliest receipt achieving a best score for
ties. Real signed runs fill its 3,000-seat boundary. A separate sorted-array oracle checks the live
cutoff across score improvements, ties and re-entry. Receipt transfers do not change qualification.

Stateful invariants exercise the wired hook and Guild through signed one-/two-transaction mints,
duplicate attempts, transfers, badge mints, locks and unlocks. An independent journal checks
ownership, provenance, nonce consumption, best scores, balance sums, cohort counts and mathematical
weight bounds. Recovery has dedicated success/failure and boundary fuzz tests.

CASPr fixture tests cover every integer coefficient and all nine rendered single hexagons.
Metadata tests parse on-chain JSON/SVG across all cohorts and lock states. The required 15 Guild
views and the external-anchor ABI retain their original types and meanings.

## Operational limitations

The key authority's game verification and pointer-content availability are off-chain trust
assumptions. This repository supplies no signing service, proof of game execution, DID ownership
verification, key custody, evidence hosting or independent audit. Certificates used in tests are
signed by a locally generated test authority in a subclass of the same abstract implementation;
no production private key is present or required.

A DID binding is unauthenticated and exclusive, as in the original Guild whose interface is
preserved. Whoever binds a `did:plc` first holds it until that badge is transferred or rebound, and
can keep it indefinitely by locking the badge; the person who controls the DID cannot displace the
claim and nobody can do it for them. An observer of a pending transaction can take the DID first.
No funds or other badges are affected. Proof of DID control (a signed claim or a commitment step)
would change the preserved mint flow or add an authority power, and is left as a decision for the
requester. Consumers must treat `tokenIdOfDid` as a first claim, not as identity.

There is no administration that can repair a bad anchor, revoked/lost direct key, or colluding
guardian quorum. The two-day cancellation opportunity requires the original wallet to remain
usable and monitored. These powers and limitations are documented in the README for operators
and badge holders.

Foundry's build lints may flag timestamp comparisons, loops with validation, `_mint` without a
receiver callback, and events after external view calls. Here time checks implement explicit
deadlines, loops are caller-paid or bounded by three guardians/supply, Guild mint behavior is
deliberately preserved, and application effects precede untrusted state-changing callbacks.
These observations do not suppress verifier analysis. Slither and Mythril were not run locally;
the launch's independent review remains outstanding.
