# RoundPot — chip in for a round

**RoundPot** is a threshold pot with a last-call deadline, built for the
[Gnome Tavern Hackathon](https://dorahacks.io/hackathon/gnome-tavern/detail)
on the Gno.land Onyx testnet (chain `onyx-1`).

Anyone opens a round with a title, a target in GNOT, a duration, and a
payee (the barkeep). Anyone chips in GNOT. The moment the pot reaches the
target, the whole pot is paid to the payee. If last call passes without
reaching the target, anyone can trigger refunds and every contributor gets
their money back. The creator can cancel a round only while it is still
empty.

This is an **assurance contract**: open contributions from anyone, one
threshold, one deadline, all-or-nothing. It is not a rotating savings
circle (no fixed per-member share, no rotation, no bidding) and not an
escrow tab (no fixed participants, no 1-to-1 hold).

## Functions

| Function | What it does |
| --- | --- |
| `CreateRound(title, target, durationMinutes, payee)` | Open a round. Returns the round id. Target ≥ 1 GNOT. |
| `Contribute(id)` | Payable. Send ugnot with the call. Pays the pot out when the target is reached. |
| `Refund(id)` | After last call, when the target was missed: refunds every contributor. Anyone may call it. |
| `Cancel(id)` | Creator only, while the round is still empty. |
| `RoundCount()` / `StatusOf(id)` / `ContributionOf(id, addr)` / `RoundInfo(id)` | Read-only views. |
| `Render(path)` | gnoweb pages: `""` lists rounds, `"round/<id>"` shows one round. |

All state-changing calls must come directly from a user (`maketx call`);
the realm checks the caller and the send envelope together, per the
[effective-gno payment guidance](https://github.com/gnolang/gno/blob/master/docs/resources/effective-gno.md#verifying-inbound-coin-payments).

## Try it locally

```bash
# Toolchain: gno v1.8.1 prebuilt binaries in ~/.gno/bin, GNOROOT at the
# matching source tree (see ../../PLAN.md Day 1 log for install steps).
export PATH="$HOME/.gno/bin:$PATH"
export GNOROOT="$HOME/tools/gno"

bash check.sh        # fmt + gno test (unit tests + end-to-end filetest)
gnodev .             # local devnet + gnoweb on http://127.0.0.1:8888
```

## Deploy to Onyx testnet

> Status: **not deployed yet — blocked on faucet funding.** The deployer key
> needs test GNOT; the faucet requires an hCaptcha solve in a browser.
> See `../PLAN.md` (Day 1 log) for the exact human step.

```bash
# 1. Fund the deployer key at https://faucet.gno.land (pick Onyx).
#    Deployer: g17p6hclwtftr23k8zpz57l6zxztugxl7q42z4rv
# 2. Deploy (from this directory):
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g17p6hclwtftr23k8zpz57l6zxztugxl7q42z4rv/roundpot" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 50000000 \
  -max-deposit 20000000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  gnome-dev
# 3. Browse: https://onyx.testnets.gno.land/r/g17p6hclwtftr23k8zpz57l6zxztugxl7q42z4rv/roundpot
```

## Status

- [x] Day 1 (2026-12-10): toolchain v1.8.1, realm + tests written, `gno test` green, local gnoweb render verified.
- [ ] Testnet deploy (blocked: faucet hCaptcha — needs a human).
- [ ] Demo video.
- [ ] DoraHacks submission (target 2026-12-16; deadline 2026-12-18 08:00 WIB).
