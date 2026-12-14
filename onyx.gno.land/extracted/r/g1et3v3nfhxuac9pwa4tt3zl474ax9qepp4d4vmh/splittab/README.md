# SplitTab — split the tavern bill on-chain

Group bill-splitting escrow as a single Gno realm, built for the
**Gnome Tavern Hackathon** (DoraHacks / Gno.land) on the Onyx testnet.

An organizer opens a split for a fixed total divided into equal shares.
Each participant pays exactly one share into escrow. When every share is
in, the organizer withdraws the full total in one transaction. If the
deadline passes incomplete — or the organizer cancels — every payer
refunds their own share in full. Payouts only ever go to the organizer
(full total, only when complete) or back to each payer. The public
`Render` board shows every split, who paid, and how much is escrowed,
readable in a browser with no wallet.

## Flow

```
CreateSplit("Dinner", 3000000, 3, 24)   // 3 GNOT total, 3 shares, 24h
PayShare(1)  // -send 1000000ugnot, once per address
PayShare(1)  // second friend
PayShare(1)  // third friend -> status full
Withdraw(1)  // organizer receives 3 GNOT
// or, incomplete/cancelled:
CancelSplit(1); Refund(1)  // each payer reclaims 1 GNOT
```

## Rules (enforced on-chain)

| Rule | Detail |
|---|---|
| Shares | 2–50 equal shares; total must divide evenly; min share 1,000 ugnot |
| Pay | Exactly one share, direct user call only, one per address, before deadline |
| Withdraw | Organizer only, only when fully paid, exactly once |
| Cancel | Organizer only, only while incomplete |
| Refund | Payer only, after cancel or deadline-incomplete, exactly once |
| Coins | Non-payable functions reject attached coins, so nothing strands |

## Run tests

Requires the Gno toolchain v1.8.1 plus its source tree for stdlibs:

```
export GNOROOT=$HOME/.gno/src/gno-1.8.1
gno test -v .
gno lint .
```

5/5 tests pass: full cycle withdraw, validation, pay guards,
cancel+refund, render.

## Deploy to Onyx testnet

Chain `onyx-1`, RPC `https://rpc.onyx.testnets.gno.land:443`,
faucet https://faucet.gno.land/ (Onyx, hCaptcha in browser).

```
gnokey add splittab-agent        # keep the mnemonic private
# fund the g1... address from the faucet, then set gnomod.toml module to
# gno.land/r/<your-g1-address>/splittab and:
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -pkgdir . -gas-fee 5000000ugnot -gas-wanted 50000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast splittab-agent
```

Then browse `https://onyx.testnets.gno.land/r/<your-g1-address>/splittab`.

## Status

Local build complete, tests green. Testnet deployment pending faucet
funding (hCaptcha step) — see `../STATE.md`.

MIT license.
