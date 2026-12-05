# PactForge

On-chain commitments, verifiable reputation badges, and puzzle treasure — three mechanics in one Gno realm, sharing a single user profile.

## What it does

**1. Commitment Stakes** — Stake ugnot on a real-world goal. A designated verifier confirms success (stake refunded, reputation +1 badge) or failure (stake goes to the penalty pool).

**2. Skill Badges** — Badges are not NFT images. They are auto-issued strings derived from verified on-chain behaviour: completing commitments or solving puzzles. Anyone can query `GetBadges(address)` to verify.

**3. Puzzle Treasure** — Creator funds a prize and publishes the SHA-256 hash of the answer. Solvers submit answers on-chain; the contract verifies the hash and pays out automatically. First N correct solvers split the reward.

All three share one `Profile` per address, so reputation is cumulative across mechanics.

## Why this design

Most hackathon projects do one mechanic. PactForge combines three **behavioural** primitives that reinforce each other: commitments build reputation, reputation is expressed as badges, and puzzles reward engagement. The integration is the point — you cannot get the badge without the on-chain action.

## Functions

| Function | Description |
|---|---|
| `CreateCommitment(goal, verifier, deadline)` | Stake ugnot on a goal (send coins with tx) |
| `VerifyCommitment(id, success)` | Verifier-only settlement |
| `GetBadges(addr)` | Query an address's verified badges |
| `CreatePuzzle(question, answerHash, maxWinners)` | Fund a puzzle prize |
| `SubmitAnswer(id, answer)` | Submit answer; hash verified; reward paid |
| `Now()` | Current chain time (unix seconds) |
| `Render(path)` | Web UI view |

## Deployment

Target: Gno.land Onyx testnet (`onyx-1`)

```bash
# Fund the deployer address first at https://faucet.gno.land (onyx-1)
# then:
bash deploy.sh
```

Deployer wallet: `g10y7prgre8y8074tjd9sezfhnd7ztyfldtkt69q`

Live URL (after deploy): `https://onyx.testnets.gno.land/r/demo/pactforge`

## Test

```bash
gno test ./...
```

## Notes

- Badges are derived from state, not minted as transferable tokens, so they cannot be bought or faked.
- All payments use the realm's banker with `BankerTypeRealmSend`; only the realm address can move pooled funds.
- Failed commitments accumulate in a penalty pool visible via `Render`.
