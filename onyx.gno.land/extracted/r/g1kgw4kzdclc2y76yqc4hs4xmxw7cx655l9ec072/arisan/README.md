# Arisan — rotating savings circle on Gno.land

An **arisan** is the Indonesian community savings circle: a group agrees on a
fixed contribution per round; every round each member contributes, and one
member who hasn't won yet takes the whole pot. Every member wins exactly once.

This realm enforces that on-chain. No admin backdoor — the creator can't touch
the pot, and anyone can settle a fully-paid round.

## Realm

`gno.land/r/moist/arisan` (testnet `onyx-1` — deployment pending M1)

## Functions

| Function | What it does |
|---|---|
| `CreateCircle(name, contribution, maxMembers)` | Start a circle (creator = member #1), returns id like `ARS-1` |
| `JoinCircle(id)` | Join an open circle; activates at maxMembers |
| `Contribute(id)` | Pay this round's share (send exactly `contribution` ugnot) |
| `SettleRound(id)` | Pay the pot to the round winner, advance the round |
| `GetCircle(id)` / `ListCircles()` | Read-only summaries |
| `Render(path)` | gnoweb page |

## Local dev (once the toolchain is installed — see ../DOSSIER.md §7)

```sh
gno test ./...        # unit tests
gnodev .              # local devnet + hot reload + web UI
```

## Testnet deploy

```sh
gnokey add moist
# fund via https://faucet.gno.land (chain onyx-1)
gnokey maketx addpkg \
  -pkgpath "gno.land/r/moist/arisan" \
  -pkgdir ./arisan \
  -gas-fee 4000ugnot -gas-wanted 4000000 \
  -chainid onyx-1 \
  -remote "https://rpc.onyx.testnets.gno.land:443" \
  moist
```

See `../scripts/deploy-testnet.sh` for the full command list.
