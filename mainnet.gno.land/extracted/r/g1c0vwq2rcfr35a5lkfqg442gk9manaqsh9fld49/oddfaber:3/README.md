# OddFaber

**Pari-mutuel prediction markets, on-chain.** OddFaber is a self-contained
[Gno](https://gno.land) realm where anyone can open a yes/no question, let
people bet on the outcome, and pay the winners from the pool. No house, no
order book, no external oracle — the odds are set by the crowd.

> A *faber* is a smith. OddFaber is the smith of odds: you bring the question,
> the crowd forges the price.

## Live

- **Testnet (Onyx):** <https://onyx.testnets.gno.land/r/g1c0vwq2rcfr35a5lkfqg442gk9manaqsh9fld49/v2/oddfaber>
- **Example market:** <https://onyx.testnets.gno.land/r/g1c0vwq2rcfr35a5lkfqg442gk9manaqsh9fld49/v2/oddfaber:1>
- **Mainnet:** `gno.land/r/g1c0vwq2rcfr35a5lkfqg442gk9manaqsh9fld49/oddfaber` (deployed, pending the network's package-approval oracle)

Note gnoweb addresses a sub-page with a colon, e.g. `…/oddfaber:1`.

---

## What it does

- **Create a market** — a yes/no question and a closing time.
- **Bet YES or NO** — back your view with `ugnot` (the native GNOT token). Every
  bet shifts the live odds.
- **Resolve** — after close, the market creator declares the true outcome.
- **Claim** — winners split the whole pot in proportion to their stake.
- **Safety net** — if a market is never resolved, everyone can reclaim their
  stake after a refund grace period.

Everything renders inside [gnoweb](https://gno.land) via the realm's `Render`
function, so the smart contract *is* the web page.

## The pari-mutuel model

A market is just two pools plus their sum:

```
yesPool   total ugnot bet on YES
noPool    total ugnot bet on NO
totalPool = yesPool + noPool
```

**Live odds** (shown on the market page):

```
implied probability of YES = yesPool / totalPool
payout multiple of YES     = totalPool / yesPool
```

**Payout** when a market resolves:

```
payout_i = stake_i * totalPool / winningPool
```

Odds are live, not locked: the final payout is determined by the pools at
**close**, not when you bet.

### Worked example

Bets: Alice 10 on YES, Bob 30 on YES, Carol 20 on NO, Dave 40 on NO.
So `yesPool = 40`, `noPool = 60`, `totalPool = 100`. If the market resolves
**YES** (`winningPool = 40`):

- Alice: `10 * 100 / 40 = 25` (+15 profit)
- Bob: `30 * 100 / 40 = 75` (+45 profit)
- Carol and Dave lose their 60.
- Total paid out: 100, exactly the pot.

### Edge cases handled

- **One-sided market** — if nobody backs the losing side, winners simply get
  their stake back (multiple 1.00x, no profit).
- **Unresolved market** — after `closeTime + 24h`, `Claim` switches to refund
  mode and returns each stake.
- **Rounding** — payouts use integer `ugnot`; floor-division dust (a few ugnot)
  stays in the realm. It is accounted for, never lost.
- **Late bets** — rejected after the close time, checked on-chain with
  `time.Now()`.
- **Double claims** — each position is marked `Claimed`, so it can only be paid
  once.
- **Betting twice** — amounts accumulate into one position per side per user.

## Files

| File | Purpose |
|---|---|
| `oddfaber.gno` | The realm: markets, betting, resolution, payouts, rendering. |
| `oddfaber_test.gno` | Tests for the payout/odds math and status transitions. |
| `gnomod.toml` | Package path and Gno language version. |

## Using it on gnoweb

Open the realm page. The **Actions** tab exposes every crossing function with a
form (or a ready-to-copy `gnokey` command):

1. `CreateMarket("Will it rain Saturday?", 60)` — opens a market that closes in
   60 minutes.
2. `Bet(1, "yes")` with `-send 1000000ugnot` — bets 1 GNOT on YES.
3. `Resolve(1, "yes")` — creator only, after close.
4. `Claim(1)` — winners withdraw.

Each market has its own page at `<realm-url>:<id>` showing live pools, shares,
payout multiples, and status.

## Run locally

Gno's toolchain targets Linux/macOS. On Windows, use **WSL**.

```sh
# install gno, gnokey, gnodev
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$PATH:$HOME/.gno/bin"

# from this directory
gno fmt ./...
gno lint ./...
gno test ./...

# boot a local chain with hot reload and a web UI
gnodev .
# open http://localhost:8888
```

## Deploy

Set the package path to your own address namespace first (this rewrites
`gnomod.toml`):

```sh
gno mod init gno.land/r/<YOUR_G1_ADDRESS>/oddfaber
```

**Testnet** (`onyx-1`, fund the address at <https://faucet.gno.land>):

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<YOUR_G1_ADDRESS>/oddfaber" \
  -pkgdir . \
  -gas-fee 200000ugnot -gas-wanted 30000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <KEY_NAME>
```

**Mainnet** (`gnoland-1`):

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<YOUR_G1_ADDRESS>/oddfaber" \
  -pkgdir . \
  -gas-fee 200000ugnot -gas-wanted 30000000 \
  -chainid gnoland-1 -remote https://rpc.gno.land:443 \
  <KEY_NAME>
```

Use `-simulate only` first to see the exact gas and storage deposit. The
storage deposit is `100 ugnot` per byte of code and state and is locked, not
spent.

On mainnet, post-genesis packages are held by the inert code-submission policy
until the on-chain package-approvals oracle (GPAO) enables them — usually within
about an hour of submission. Track a package at <https://gpas.gno.land>.

## Design notes and roadmap

- **Resolution** is creator-driven for v1, which keeps the realm self-contained
  and dependency-free. The roadmap is an optimistic resolution with a dispute
  window, then community voting weighted by stake.
- **Fees** are 0% today ("no house"). A small configurable protocol fee is a
  one-line addition.
- **Storage** uses `avl.Tree` (not a monolithic `map`) so reads stay `O(log n)`
  and gas stays low as the market count grows.
- **Integer math** avoids floating point; `mulDiv` reduces overflow, and a
  stake cap keeps payouts comfortably inside `int64`.

## License

MIT.
