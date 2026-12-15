# PromiseLedger

On-chain commitment tracker on Gno.land. Make a public promise, check in
daily with a proof link, keep your streak. Miss a day, the streak resets —
the ledger never lies.

## Why

Habit apps are private and editable: streaks can be backdated, quietly
reset, or faked. PromiseLedger puts the commitment and every check-in in
a Gno realm. Anyone can verify a streak; nobody can backdate one,
because the check-in day is derived from block time, not user input.

## How it works

1. `CreatePromise(title, days)` — start a promise (1–365 check-ins,
   title up to 120 chars). Returns the promise id.
2. `CheckIn(id, proofURL)` — owner only, one check-in per UTC day,
   proof must be an `https://` URL. Consecutive days grow the streak;
   a gap resets it to 1. Check-ins stop once the target is reached.
3. `Render(path)` — gnoweb page: leaderboard sorted by streak, and a
   per-promise page (`Render("1")`) with the latest proof links.
4. `Count()` / `StreakOf(id)` — read-only queries for other realms/apps.

## Anti-cheat

- One check-in per promise per UTC day, enforced by block time.
- Only the promise owner can check in (`cur.Previous().Address()`).
- Proof URL is mandatory, https-only, stored on-chain.
- Streak and best streak are computed by the realm, never self-reported.
- Titles are markdown-sanitized in `Render`, so a promise cannot inject
  fake headings or links into the leaderboard.

## Develop

Requires the Gno toolchain (tested with v1.9.0,
https://docs.gno.land/builders/install/):

```sh
gno fmt ./...
gno lint ./...
gno test . -v   # 5 tests: create+check-in, owner-only, https proof,
                # double check-in abort, invalid days abort
```

## Deploy (Onyx testnet, then mainnet)

The module path in `gnomod.toml` must be your address namespace,
`gno.land/r/<your-g1-address>/promiseledger`, and must match `-pkgpath`.

```sh
gnokey add promiseledger
# fund the address at https://faucet.gno.land (Onyx), then:
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/promiseledger" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  promiseledger
# live at https://onyx.testnets.gno.land/r/<your-g1-address>/promiseledger
```

## Status

Built for the Gnome Tavern Hackathon. Code compiles, lints and passes
tests locally; testnet deployment is the next step, followed by the
DoraHacks submission before the 2026-12-16 01:00 UTC screening cutoff
and a mainnet deploy before 2026-12-18 01:00 UTC.
