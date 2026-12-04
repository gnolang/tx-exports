# Fatelez Oracle Board

A small binary prediction-market realm for Gno.land, built for the **Onyx
testnet** (`onyx-1`).

Anyone can create a market with a question and a unix-second deadline, stake a
declared amount of ugnot on **Yes** or **No** before the deadline, and — after
the creator resolves it — winners claim a pro-rata share of the pool.

- Module path: `gno.land/r/fatelez/oracleboard`
- Package: `oracleboard`
- Toolchain: Gno **v1.8.1**

## What it does

Each market stores:

| Field | Meaning |
| --- | --- |
| `question` | The market question |
| `creator` | Address that may resolve the market |
| `deadline` | Unix seconds; staking closes at this time |
| `resolved`, `outcome` | Resolution state and winning side |
| `totalYes`, `totalNo` | Recorded pool per side, in ugnot |
| `positions` | Per-address `yesAmount` / `noAmount` |
| `claimed` | Per-address double-claim guard |

Public API:

- `CreateMarket(cur realm, question string, deadline int64) int` — creates a
  market and returns its sequential ID (starting at 1). The deadline must be in
  the future.
- `Stake(cur realm, marketID int, sideYes bool, amount int64)` — records the
  caller's position and adds the amount to the selected pool.
- `Resolve(cur realm, marketID int, outcome bool)` — creator-only, at or after
  the deadline, exactly once.
- `Claim(cur realm, marketID int) int64` — pays out
  `winningStake * totalPool / winningPool` with integer division, returns the
  amount, and marks the caller as claimed.
- `Render(path string)` — gnoweb view: no path lists all markets, a numeric
  path shows one market's details.

### Accounting demo, not custody

**V1 does not move or hold coins.** `Stake` records a *declared* ugnot amount;
no `ugnot` is transferred into the realm, and `Claim` only computes and records
a payout number. This is intentional per the v1 spec (`std.Banker`/banker
custody is out of scope). Do not treat balances here as redeemable funds.

### Design choices

- **Time source:** `time.Now()` is used directly; in Gno it returns the
  deterministic block time, and in `gno test` the time can be set with
  `testing.SetContext`. No `nowUnix` parameter was needed, so the public API
  matches the spec's primary signatures.
- **Deadline boundaries:** staking is allowed while `now < deadline`; resolution
  is allowed when `now >= deadline`. At the exact deadline, staking is closed
  and resolution is open.
- **Rounding:** payout uses floor integer division. Any remainder stays
  unaccounted (there is no custody to return it from).
- **Losers:** `Claim` returns `0` for a losing position and marks it claimed, so
  a second call aborts with `already claimed`.
- **Guards:** unknown market IDs, empty questions, non-positive stakes,
  stakes after the deadline, double resolution, non-creator resolution, and
  early claims all abort with a descriptive message.
- Addresses and integer amounts are ordinary Gno `address` / `int64` values;
  no external package dependencies are used.

## Files

- `gnomod.toml` — module `gno.land/r/fatelez/oracleboard`, gno `0.9`
  (the module format/version used by toolchain v1.8.1).
- `oracleboard.gno` — the realm.
- `oracleboard_test.gno` — tests for happy paths and guard rails.
- `README.md` — this file.

## Run tests locally

With the provided Gno v1.8.1 toolchain:

```bash
GNOROOT=/home/hatch/workspace/gno-tools/gnoroot \
  ~/workspace/gno-tools/bin/gno test .
GNOROOT=/home/hatch/workspace/gno-tools/gnoroot \
  ~/workspace/gno-tools/bin/gno lint .
```

Note: the prebuilt binary's compiled-in `GNOROOT` is `/__w/gno/gno`, which does
not exist on this machine. The matching v1.8.1 source was fetched to
`/home/hatch/workspace/gno-tools/gnoroot`, and `GNOROOT` is pointed at it so the
compiler can find the standard library. Both commands pass: `gno test .` is OK
and `gno lint .` reports no issues.

## Deploy to Onyx testnet

RPC: `https://rpc.onyx.testnets.gno.land:443` · Chain ID: `onyx-1` ·
Faucet: <https://onyx.testnets.gno.land/faucet>

Set up a key (once), fund it from the faucet, then publish the package:

```bash
gnokey add fatelez

# Copy your address, open the faucet, and request testnet GNOT:
gnokey list

# Deploy the realm (run from this directory):
gnokey maketx addpkg \
  -pkgpath gno.land/r/fatelez/oracleboard \
  -pkgdir . \
  -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  -gas-wanted 5000000 \
  -gas-fee 2000000ugnot \
  -broadcast \
  fatelez
```

Confirm the package is live:

```bash
gnokey query vm/qfile \
  -data "gno.land/r/fatelez/oracleboard" \
  -remote https://rpc.onyx.testnets.gno.land:443
```

## `gnokey maketx call` examples

Common flags are abbreviated below; keep them identical for every call:

```bash
RPC=https://rpc.onyx.testnets.gno.land:443
PKG=gno.land/r/fatelez/oracleboard
COMMON="-chainid onyx-1 -remote $RPC -gas-wanted 3000000 -gas-fee 1000000ugnot -broadcast"
```

### 1. `CreateMarket` — create a market

Arguments: `question` (string), `deadline` (unix seconds, int64).

```bash
DEADLINE=$(( $(date +%s) + 86400 ))   # 24 hours from now

gnokey maketx call $COMMON \
  -func CreateMarket \
  -args "Will GNO close above 1 USD on Friday?" \
  -args "$DEADLINE" \
  $PKG \
  fatelez
```

The transaction result contains the new market ID (the first market is `1`).

### 2. `Stake` — stake on Yes or No

Arguments: `marketID` (int), `sideYes` (bool), `amount` (int64 ugnot).

```bash
# Stake 1000000 ugnot on YES in market 1
gnokey maketx call $COMMON \
  -func Stake \
  -args 1 \
  -args true \
  -args 1000000 \
  $PKG \
  fatelez

# Stake 500000 ugnot on NO in market 1
gnokey maketx call $COMMON \
  -func Stake \
  -args 1 \
  -args false \
  -args 500000 \
  $PKG \
  fatelez
```

### 3. `Resolve` — creator resolves after the deadline

Arguments: `marketID` (int), `outcome` (bool, `true` = Yes wins).

```bash
gnokey maketx call $COMMON \
  -func Resolve \
  -args 1 \
  -args true \
  $PKG \
  fatelez
```

Only the market creator can call this, only once, and only after the deadline.

### 4. `Claim` — claim a payout

Argument: `marketID` (int). Returns the payout in ugnot (accounting only).

```bash
gnokey maketx call $COMMON \
  -func Claim \
  -args 1 \
  $PKG \
  fatelez
```

### 5. `Render` — read the board

`Render` is a view function; query it rather than sending a transaction:

```bash
# List all markets
gnokey query vm/qrender \
  -data "$PKG:" \
  -remote $RPC

# Show market 1
gnokey query vm/qrender \
  -data "$PKG:1" \
  -remote $RPC
```

You can also browse `https://gno.land/r/fatelez/oracleboard` on gnoweb once the
package is published (or the Onyx gnoweb equivalent configured for the testnet).

## Limitations

- No real coin custody or transfers (accounting demo, as noted above).
- No fees, oracle integration, or dispute window.
- Rounding dust is not redistributed.
- Questions are rendered as-is; there is no markdown escaping beyond plain
  gnoweb markdown output.
