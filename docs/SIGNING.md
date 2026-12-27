# Score certificates, version 2

The signature scheme is secp256k1 ECDSA over the EIP-712 Keccak-256 digest. The launched hook accepts
only `0x293a101C65A367263141E0F354f1c6fCD190CEf3`; there is no ERC-1271 adapter, Safe, key rotation,
`personal_sign` prefix, or EIP-191 text-message substitution. Supply a 65-byte `r || s || v`
signature with low `s` and `v` of 27 or 28. OpenZeppelin ECDSA validates these constraints.

The EIP-712 domain is:

| Field | Value |
| --- | --- |
| name | `Master Scoreboard Counter` |
| version | `2` |
| chainId | `11155111` for this launch |
| verifyingContract | Confirmed deployed **MasterScoreboardHook** address |

## ScoreAuthorization tuple

ABI encoding uses the following field order. The EIP-712 primary type is **VerifiedScore**,
although the Solidity struct is named `HouseCollections.ScoreAuthorization`.

| Field | Solidity/EIP-712 type | Meaning |
| --- | --- | --- |
| player | address | Must be mint caller and current source owner |
| level | uint8 | 1–6 |
| score | uint256 | Verified composite score; zero is allowed |
| replayHash | bytes32 | Nonzero replay identifier; globally single-use at mint |
| pointerHash | bytes32 | `keccak256(bytes(pointer))`, over exact UTF-8 bytes |
| sourceCollection | address | Registered ERC-721 collection |
| sourceTokenId | uint256 | Source token owned by player at mint |
| modeId | uint8 | 1–9 |
| setId | uint8 | 1–43 |
| nonce | uint256 | Arbitrary unique number per player; zero is valid |
| deadline | uint256 | Unix timestamp, inclusive, checked at attestation and mint |

The exact type string (no newlines or extra whitespace) is:

```text
VerifiedScore(address player,uint8 level,uint256 score,bytes32 replayHash,bytes32 pointerHash,address sourceCollection,uint256 sourceTokenId,uint8 modeId,uint8 setId,uint256 nonce,uint256 deadline)
```

```text
structHash = keccak256(abi.encode(SCORE_TYPEHASH,
  player, level, score, replayHash, pointerHash, sourceCollection,
  sourceTokenId, modeId, setId, nonce, deadline))
digest = keccak256(0x1901 || domainSeparator || structHash)
```

`scoreDigest(authorization)` returns that digest for comparison with the signing backend. The
tests independently encode every field and the domain, rather than only signing the helper's
output. Source collection, source ID, player, dimensions, pointer hash, replay, nonce and deadline
are all covered by tamper tests. The stored attestation is keyed by the full domain-bound digest,
so changing chain IDs also invalidates already-recorded pending attestations.

Use `eth_signTypedData_v4`-compatible encoding. Do not sign the textual hex representation of the
digest, normalize or change the pointer after signing, or confuse standardized SHA3-256 with
Ethereum Keccak-256. An IPFS or HTTPS pointer is only a stored pointer; the contract does not fetch
or authenticate its content. The operator must ensure the evidence and score agree.

## Transaction flows

1. Obtain a source NFT from a registered collection and a certificate for that wallet/source.
2. Submit either `scoreboardMintWithSig(authorization,pointer,certificate)` from `player`, or relay
   `attestScore(authorization,certificate)` and subsequently call `scoreboardMint(authorization,pointer)`
   from `player`.
3. Observe `ScoreboardMinted` for the receipt ID and all recorded dimensions. Read `receiptOf(id)`
   or `tokenURI(id)` for the permanent evidence pointer.

Attestation alone changes neither ranking nor supply, consumes no nonce, and reserves no source
or replay. Repeated valid relays before redemption are idempotent. After redemption the same
player nonce is rejected in both paths, even if a different certificate reuses it. Different players
may use the same nonce. Certificates with different unused nonces can be redeemed in any order.
Failed source checks or receiver callbacks roll back all writes, including an atomic attestation.

The 1-TX and 2-TX labels count scoreboard transactions, excluding acquisition of the source NFT.
Neither path allows a relayer to mint on the player's behalf. A transaction with nonzero ETH reverts.

## Collection registration

The same version-2 domain applies to `HouseCollection(address collection)`. Anyone can relay its
signature to `registerCollection(collection,certificate)`. The address must implement ERC-721 via
ERC-165 at registration and at redemption. The two constructor-provided sources are checked at
first use rather than in the constructor.

Membership certificates intentionally have no expiry or separate nonce: collection membership
is permanent, and the address itself is a unique, one-use registration key. Duplicate registration
reverts. There is no revocation method. This policy is different from time-limited score certificates.
