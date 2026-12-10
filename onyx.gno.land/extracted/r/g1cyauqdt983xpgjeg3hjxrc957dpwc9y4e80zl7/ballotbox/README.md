# BallotBox — on-chain polls on Gno.land

BallotBox is a small, complete **realm** (smart contract) for the
Gnome Tavern Hackathon on DoraHacks. It is a public poll board that
lives entirely on-chain:

- **Anyone** can open a poll.
- The **creator** adds 2–6 options (only before the first vote).
- **Every address votes exactly once** per poll — enforced by the realm.
- The creator can **close** a poll, freezing the result forever.
- Results render as a public web page via the realm's `Render`
  function (gnoweb): **no frontend, no server, no wallet needed to read**.

It is deliberately coin-free: no deposits, no transfers, nothing to
rug. The whole project is one Gno package with zero external
dependencies, plus a full unit-test suite.

## Layout

| File | What it is |
| --- | --- |
| `ballotbox.gno` | The realm: poll state, rules, and `Render` board |
| `ballotbox_test.gno` | 7 unit tests covering the full flow and every rule |
| `gnomod.toml` | Module `gno.land/r/oyolo/ballotbox` (Gno 0.9) |
| `DEMO.md` | Script for the demo video |

## Quick start (local)

You need the Gno toolchain (tested with **v1.8.1**):

```sh
# Precompiled binaries: https://github.com/gnolang/gno/releases
export PATH="$HOME/.gno/bin:$PATH"
# The release binary needs the source tree for its standard library:
export GNOROOT=/path/to/gno-1.8.1   # unpacked source of the same release

gno lint .
gno test -v .
```

Expected: `ok` with all 7 tests passing.

## Using the realm

```sh
# Create a poll (returns its id)
gnokey maketx call <you> \
  --pkgpath gno.land/r/<namespace>/ballotbox \
  --func CreatePoll --args "Best night to visit the tavern?" \
  --gas-fee 1000000ugnot --gas-wanted 2000000 \
  --remote https://rpc.onyx.testnets.gno.land --broadcast

# Add options (creator only, before the first vote)
gnokey maketx call <you> --pkgpath ... --func AddOption --args 0 --args "Friday" ...
gnokey maketx call <you> --pkgpath ... --func AddOption --args 0 --args "Saturday" ...

# Vote (once per address)
gnokey maketx call <you> --pkgpath ... --func Vote --args 0 --args 1 ...

# Close the poll (creator only)
gnokey maketx call <you> --pkgpath ... --func ClosePoll --args 0 ...
```

Then open the realm in a browser — gnoweb renders the board and each
poll's live results with vote bars, straight from chain state.

## Deploy (testnet)

```sh
gnokey maketx addpkg <you> \
  --pkgpath gno.land/r/<namespace>/ballotbox \
  --pkgdir . \
  --gas-fee 60000000ugnot --gas-wanted 40000000 \
  --broadcast --remote https://rpc.onyx.testnets.gno.land
```

Notes learned from the testnet: fees must be denominated in `ugnot`,
and a realm of this size needs roughly 20M+ gas, so ask for 40M.

## Status

- [x] Realm written, `gno lint` clean
- [x] All 7 unit tests green (Gno v1.8.1)
- [ ] Testnet deployment (needs a faucet drip — the Onyx faucet is hCaptcha-gated)
- [ ] Demo video (script in `DEMO.md`)

Built for the [Gnome Tavern Hackathon](https://dorahacks.io/hackathon/gnome-tavern)
($40,000 prize pool in GNOT, submissions close 2026-12-18 01:00 UTC).
Entrant: OYOLO (DoraHacks @oyolo).
