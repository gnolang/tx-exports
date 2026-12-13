# Riddle 🔮

**A one-line riddle duel played entirely on Gno.land.**

Every round is two cheap messages: any account posts a riddle (one tx), and the
first account to post the answer (one tx) takes a point on-chain. The answer is
*committed* to the round at post time via an on-chain hash, so the riddle can't
be adapted to the question after the fact.

## How it works

```
Alice (post):      H = sha256( "riddle|1|" + answer + "|" + who + "|" + nextBlock )
                   chain stores  { riddle, why, who, H, startBlock }

   ... any block within the solve window ...

Bob (solve):       chain recomputes sha256( "riddle|1|" + bobAnswer + "|" + who + "|" + startBlock )
                   if it equals H and the window is open: Bob gets +1
```

- **commit-reveal, on-chain only.** No server, no off-chain state, no trust: the
  whole duel is a state change per move, observable by anyone via gnoweb or the
  indexer.
- **The commit binds the answer to the round at post time.** Whoever posts can
  see the answer later (transparency by design — this is a demo, not a wager),
  but nobody can swap a riddle to a pre-computed answer: the hash would have to
  match.
- **Solve window** — rounds stay open for a fixed number of blocks after post,
  then expire. Short rounds keep the pace tight for a demo.

## What a judge sees in 60 seconds

1. Open the live gnoweb link from the submission.
2. Hit **Post** with any riddle you like → the round card appears with a hash.
3. In the browser, hit **Solve** with the answer on the card → leaderboad updates.
4. Refresh — the state persists on-chain. Try to solve a solved/expired round →
   it's refused. Nothing breaks, it's all one page.

## Files

- `riddle.gno` — realm: Post, Solve, committee, leaderboard, render
- `riddle_test.gno` — unit tests (same package; `gno test ./...`)
- `gnomod.toml` — module + deploy metadata

## Local build & test

```sh
export PATH=$PATH:$HOME/.gno/bin
gno fmt ./...
gno lint ./...
gno test ./...
```

`gno key` is not required for `gno test` (the test runtime provides a keyring
locally). All tests must pass before deploy.

## Deploy (testnet onyx-1)

```sh
gnokey add riddle         # interactive: passphrase prompted
gnokey list               # note the g1... address and index
# fund: paste the g1... at https://faucet.gno.land  (select onyx-1)
gnokey query bank/balances/<g1-addr> -remote https://rpc.onyx.testnets.gno.land:443
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<g1-addr>/riddle" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  riddle
```

Live page: `https://onyx.testnets.gno.land/r/<g1-addr>/riddle`

Mainnet: same flow against `-chainid gnoland-1 -remote https://rpc.gno.land:443`
with real GNOT funds (per the hackathon rules, from the organizer's GNOT batch
or your own funds).

## Rules from the Gno Taver hackathon (this build complies)

- ✅ Live deployment to on-chain (testnet onyx-1 + mainnet gnoland-1)
- ✅ Public GitHub repo with README
- ✅ Realm (not a mockup, not a fork of another entry)
- ✅ Original: no other DoraHacks entry plays a riddle duel on Gno
- ✅ Name does not begin with "Gno" / "Gnome" (project name: *riddle*)
- ✅ Gno-component = the realm itself (state + hash commit, no external service)