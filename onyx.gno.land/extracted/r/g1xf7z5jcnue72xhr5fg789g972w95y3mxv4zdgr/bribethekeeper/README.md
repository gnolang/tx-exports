# Bribe the Keeper — realm

A deterministic tavern-keeper game realm. Eight turns, one keeper, three
locks (Copper / Silver / Golden Relic). The keeper is a **deterministic
personality engine** — fixed move tables per keeper, replayed on-chain from
the player's transcript. It is **not an LLM** and never claims to be one:
the same transcript against the same keeper always produces the same result.

**Gold is score only** (purse, bribes, loot, score — fictional points, never
a token, never withdrawable). **GNOT is the pool only** (ranked stakes +
patron tips in, epoch prizes out).

Engine and economy implement `../ENGINE-SPEC.md` exactly, including the
coordinator clarifications: Forgetful decay (-4 Trust at turns 2..8) applies
only to keeper 3; Listen neither consumes nor is boosted by a pending tell
bonus (a 0-Trust non-Listen move does consume it); thrown-out beats
full-clear on the same move (locks opened still count); the Bribe repeat
counter is shared across tiers; Grab after exactly 8 moves is valid;
transcripts are strict uppercase, per-token whitespace trimmed, empty
tokens rejected.

Balance tuning constants (move tables, repeat/tell/bribe percentages,
lock thresholds/loot, prize/share percentages) live in one block at the
top of `bribe_the_keeper.gno` for easy patching. If numbers change, also
update the numbers quoted in the Render copy and the test vectors.

## Deploy placeholder — READ BEFORE DEPLOYING

`gnomod.toml` currently contains a **placeholder** module path:

```
module = "gno.land/r/g1z7fzltj6wxwm4kvutrf5l0z8mkwkzzkl3q36ac/bribethekeeper"
```

The address segment is a local dev address used only so `gno test`/`lint`
accept the path (the literal `gno.land/r/DEPLOYER/bribe-the-keeper` is
rejected as an invalid package path, and a hyphenated final element fails
lint's package-name check — hence `bribethekeeper`, no hyphens).

At deploy time, change the address segment to the **deployer's own g1
address** (only that account can deploy under its address namespace), e.g.
`gno.land/r/<deployer-g1>/bribethekeeper`. The realm owner (pause control
only) is whoever deploys: `init` records the deployer address. Also update
the `realmAddr()` helper in the test file if the path changes.

Nothing here has been deployed. No keys, no funding, no push were part of
building this.

## Functions

Crossing (state-changing, call with `cross(cur)` / maketx call):

| Function | Attached coins | Notes |
|---|---|---|
| `SubmitRanked(name string, isAgent bool, transcript string) int64` | exactly `50000ugnot` | One ranked attempt per wallet per chain-day (17280 blocks). Keeper = `chainDay % 4`. Returns entry id. Name sanitized, ≤24 chars. |
| `Tip(amount int64) int64` | exactly `amount` ugnot | Patron tip into the pool; buys nothing. Returns new pool. |
| `SettleEpoch(epochId int64) int64` | — | Anyone, once current epoch > `epochId`, once per epoch. 90% of pool split 50/30/20 among top-3 full clears (score desc, earliest entry wins ties; third share takes rounding remainder). Missing winners' shares + 10% seed stay in pool. No full clears: whole pool rolls over. Returns total allocated. |
| `Claim(epochId int64) int64` | — | Caller claims own prize within 30 days (30×17280 blocks) of settlement. Zeroed before sending. |
| `SweepExpired(epochId int64) int64` | — | Anyone, after claim deadline; unclaimed prizes return to the pool. Idempotent. |
| `SetPaused(p bool)` | — | Owner (deployer) only. Blocks `SubmitRanked` only; Tip/Settle/Claim/Sweep always work. |

There is **no owner withdraw** function, and no way for the owner to move
pool funds. Ever.

Views (read-only):

- `KeeperToday() int` — 0 Greedy, 1 Paranoid, 2 Romantic Poet, 3 Forgetful.
- `DayInfo() string`, `PoolInfo() string` — `key=value` pairs.
- `ReplayTranscript(keeperId, transcript) string` — free preview:
  `score,locks,fullClear,thrownOut,bribesGold,turnsUsed,finalTrust,finalSuspicion`.
  Panics on invalid transcripts exactly as `SubmitRanked` would.
- `LeaderboardCSV(epoch) string`, `EntryCSV(id) string` ("" if missing),
  `ClaimableOf(epoch, addr) int64`.

Render pages (gnoweb, path without leading slash): `""` home,
`leaderboard`, `pool`, `agents`, `replay/<entryId>`.

Transcript tokens: `L` Listen, `F` Flatter, `B10`/`B25`/`B50` Bribe
(10/25/50 gold from a 200-gold purse), `X` Bluff, `N` Name-drop,
`T` Threaten, final `G` Grab & Run (only with ≥1 lock open, no turn
consumed). Max 9 tokens; a run is 8 moves unless it ends early by grab,
full clear, or thrown out (suspicion 100).

## Security notes

- **Coin intake** uses the current v1.8 idiom from
  `r/demo/defi/atomicswap` / `r/demo/disperse`: `unsafe.OriginSend()` for
  the attached envelope, guarded by `cur.Previous().IsUserCall()`. Only a
  direct user call (maketx call) is accepted for `SubmitRanked`/`Tip`:
  an intermediate realm or maketx-run ephemeral realm could attach coins,
  spend the envelope elsewhere, and leave `OriginSend()` describing a
  phantom payment that would credit the pool with GNOT never received.
  Consequence: agents need their own wallet and must call directly;
  calls routed through another realm are rejected (documented on the
  `agents` Render page). Exactly one coin, denom `ugnot`, exact amount —
  zero/under/over/wrong-denom/multi-coin all abort.
- **Coin payout** uses `banker.NewBanker(banker.BankerTypeRealmSend, cur)`
  created fresh inside `Claim`, never stored in state and never passed to
  other code (a stored/passed banker is an irrevocable spending grant).
  Claimable is zeroed **before** `SendCoins`; double claim aborts. If the
  send itself panics, the whole tx reverts, so no half-paid state exists.
- **Order of operations**: all validation (pause, stake, daily slot,
  transcript replay) happens before any state mutation in `SubmitRanked`;
  settlement marks the epoch settled in the same tx that allocates, and a
  second settle aborts; sweep marks swept and zeroes claimable before
  crediting the pool.
- **Integer overflow**: pool credits are overflow-checked against int64;
  percentage math uses a decomposition (`pctOf`) that cannot overflow for
  any non-negative int64 amount. Claimable accumulation is checked.
- **Epoch boundary**: entries belong to the epoch of their submission day;
  settlement requires current epoch strictly greater than the settled
  epoch, so an epoch can never be settled while entries can still join it.
  Settling several old epochs in any order is possible; each settlement
  takes 90% of the pool as it stands at that moment (spec behavior —
  settle promptly to keep epochs' prizes aligned with their stakes).
- **Claim races**: claim is valid up to and including the deadline height;
  sweep requires height strictly greater than the deadline, so claim and
  sweep can never both succeed for the same coins. A wallet that wins two
  shares (two top entries on different days) accumulates one claimable
  balance and claims once; sweep dedupes winner addresses.
- **Scaling**: each epoch's top-3 full clears are maintained incrementally
  at submit time, so `SettleEpoch` is O(1) in total entries. Leaderboard
  Render/CSV iterate all entries — those are read-only queries, but a very
  large entry count will make them slow; paginate before mainnet-scale use.
- **Tracked pool vs realm balance**: the pool is tracked in state. Coins
  sent directly to the realm address outside `SubmitRanked`/`Tip` are not
  credited to the pool and cannot be recovered (no withdraw exists) — do
  not send GNOT to the realm address directly.
- **Pause** can only stop new ranked stakes. It cannot freeze tips,
  settlement, claims, or sweeps, so the owner cannot trap prizes.

## Tests

```
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno fmt -w .
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno lint .
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno test -v .
```

21 tests: engine vectors (full clear per keeper, grab banking, last call,
thrown out, repeat decay, tell bonus incl. 0-Trust consumption, Forgetful
decay, bribe tiers/purse/shared counter, invalid transcripts), exact-stake
enforcement (zero/under/over/wrong denom/multi-coin), one-ranked-per-day,
tip crediting/mismatch, name sanitization, epoch split math (1/2/3 winners,
dust, rollover, tie-break, same-wallet two shares, top-3 displacement),
claim deadline boundary + double-claim, sweep expiry + idempotence, pause
scope, views/Render, overflow-safe percentages. Attached coins are
simulated with `testing.SetContext` (user realm + `OriginSend`) and
`testing.IssueCoins` for claim payouts.
