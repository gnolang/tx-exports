# ArisanKu — Prepaid Rotating Savings Circle

## What & Why Prepaid Arisan
Arisan is a traditional Indonesian rotating savings and credit association (ROSCA) where a group of members contribute a fixed amount regularly, and one member takes the pot each round. 

Traditional arisans suffer from default risk: members who collect early in the cycle may stop paying in subsequent rounds. **ArisanKu** solves this entirely with a **prepaid model**: all rounds are fully prepaid upfront during joining (`amtPerRound * totalRounds`), eliminating mid-cycle defaults and ensuring 100% solvency and trust.

## How It Works
1. **NewArisan(amtPerRound, totalRounds)**: Creator initializes the Arisan circle specifying the contribution amount per round and total rounds.
2. **JoinArisan()**: Members join by depositing the exact total required amount upfront (`amtPerRound * totalRounds`).
3. **StartArisan()**: Creator starts the circle once all members have joined, locking in the rotation schedule (join order).
4. **ClaimRound(cur realm)**: The scheduled winner (or creator) claims the pot (`amtPerRound * len(members)`) each round.
5. **Render(path)**: Renders the current state, member list, and rotation schedule.

## Functions Table

| Function | Parameters | Description |
|---|---|---|
| `NewArisan` | `amtPerRound int64`, `totalRounds int` | Initializes a new prepaid arisan circle (creator only). |
| `JoinArisan` | None (value attached) | Joins the active arisan by depositing `amtPerRound * totalRounds`. |
| `StartArisan` | None | Locks member list, assigns random rotation schedule, and starts round 1. |
| `ClaimRound` | `cur realm` | Disburses the round pot (`amtPerRound * members`) to the scheduled winner or creator. |
| `Render` | `path string` | Returns Markdown representation of the arisan status and schedule. |

## Run Tests
To run the test suite locally, execute:

```bash
GNOROOT=~/.gno/gno-src ~/.gno/bin/gno test .
```

## Deploy to Onyx Testnet
1. Fund your wallet using the Onyx testnet faucet at [https://faucet.gno.land](https://faucet.gno.land) (select Onyx network).
2. Broadcast the deployment transaction using `gnokey`:

```bash
gnokey maketx addpkg \
  -pkgpath gno.land/r/g1vvq0y874epwe4mwmje76mj4lcg7eka02x55gvj/arisanku2 \
  -pkgdir . \
  -gas-fee 1000000ugnot \
  -gas-wanted 100000000 \
  -max-deposit 20000000ugnot \
  -broadcast \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  builderkey
```

## Demo Steps
1. **Create**: Creator calls `NewArisan(1000000, 2)` for a 2-round arisan with 1,000,000 ugnot per round.
2. **Join**: 2 members call `JoinArisan()` with 2,000,000 ugnot each deposited upfront.
3. **Start**: Creator calls `StartArisan()` to lock rotations and begin Round 1.
4. **Claim x2**: Scheduled winners (or creator) call `ClaimRound` for Round 1 and Round 2 respectively until completion.

## Status & Notes
- **Status**: Tests pass successfully (`gno test .`), deployment pending faucet funding.
- **Note**: Built for the Gnome Tavern Hackathon, AI-assisted.
