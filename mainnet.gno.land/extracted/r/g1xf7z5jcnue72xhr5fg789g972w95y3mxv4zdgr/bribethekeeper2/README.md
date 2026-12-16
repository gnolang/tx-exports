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

**Assists** (2026-12-12): tokens `E`/`U`/`S`/`R`/`I` never consume a
turn, each kind at most once per transcript, and each carries a gold
score penalty subtracted in every ending (floored at 0). Ranked play
allows at most one assist token, backed by a same-day `BuyAssist`
credit (below); guest preview transcripts may combine kinds. Round is
+7 Trust / -10 Suspicion — the locked +8 tied the Paranoid pure best
(1000) in the exhaustive balance sim (`qa/sim.mjs` `runAssists`), so the
amount was tuned minimally to +7 with price/penalty unchanged; every
keeper's assisted best is then strictly below its pure best.

Balance tuning constants (move tables, repeat/tell/bribe percentages,
lock thresholds/loot, prize/share percentages) live in one block at the
top of `bribe_the_keeper.gno` for easy patching. If numbers change, also
update the numbers quoted in the Render copy and the test vectors.

## Deployment

The assist build deploys as a fresh realm (same deployer) at
`gno.land/r/g1xf7z5jcnue72xhr5fg789g972w95y3mxv4zdgr/bribethekeeper2`
(package `bribethekeeper2`). The earlier no-assist build is live on
Onyx testnet since 2026-12-12 (height 1797262, TX
`qpk3IwtWsh8lDgd/AQ/+AX+u4OXOah3LXDKfT9KiQg8=`) at `.../bribethekeeper`.

Deploy package is `bribe_the_keeper.gno` + this README + `gnomod.toml`
only; it excludes `*_test.gno` (internal test material — never publish).
`gnomod.toml` module path:

```
module = "gno.land/r/g1xf7z5jcnue72xhr5fg789g972w95y3mxv4zdgr/bribethekeeper2"
```

The realm owner (pause control only) is the deployer: `init` records the
deployer address. Test file `realmAddr()` matches this path.

## Functions

Crossing (state-changing, call with `cross(cur)` / maketx call):

| Function | Attached coins | Notes |
|---|---|---|
| `SubmitRanked(name string, isAgent bool, transcript string) int64` | exactly `50000ugnot` | One ranked attempt per wallet per chain-day (17280 blocks). Keeper = `chainDay % 4`. Returns entry id. Name sanitized, ≤24 chars. At most one assist token, and only with a matching unused `BuyAssist` credit from today (consumed on submit). |
| `BuyAssist(kind string) int64` | exactly the kind's price | Kinds: `extra` 50000, `undo` 30000, `scout` 20000, `round` 20000, `insurance` 40000 ugnot. Payment feeds the pool immediately; returns new pool. One unused credit per wallet per chain-day, bought before today's ranked attempt; expires at day end, no refund. Blocked while paused. |
| `Tip(amount int64) int64` | exactly `amount` ugnot | Patron tip into the pool; buys nothing. Returns new pool. |
| `SettleEpoch(epochId int64) int64` | — | Anyone, once current epoch > `epochId`, once per epoch. 90% of pool split 50/30/20 among top-3 full clears (score desc, earliest entry wins ties; third share takes rounding remainder). Missing winners' shares + 10% seed stay in pool. No full clears: whole pool rolls over. Returns total allocated. |
| `Claim(epochId int64) int64` | — | Caller claims own prize within 30 days (30×17280 blocks) of settlement. Zeroed before sending. |
| `SweepExpired(epochId int64) int64` | — | Anyone, after claim deadline; unclaimed prizes return to the pool. Idempotent. |
| `SetPaused(p bool)` | — | Owner (deployer) only. Blocks `SubmitRanked` and `BuyAssist`; Tip/Settle/Claim/Sweep always work. |

There is **no owner withdraw** function, and no way for the owner to move
pool funds. Ever.

Views (read-only):

- `KeeperToday() int` — 0 Greedy, 1 Paranoid, 2 Romantic Poet, 3 Forgetful.
- `DayInfo() string`, `PoolInfo() string` — `key=value` pairs.
- `ReplayTranscript(keeperId, transcript) string` — free preview:
  `score,locks,fullClear,thrownOut,bribesGold,turnsUsed,finalTrust,finalSuspicion`
  (score includes assist penalties). Assist tokens allowed with no
  credit check, multiple kinds may combine. Panics on an invalid
  transcript.
- `LeaderboardCSV(epoch) string`, `EntryCSV(id) string` ("" if missing),
  `ClaimableOf(epoch, addr) int64`. Entry rows end with
  `...,turnsUsed,assistKind,assistPenalty` (assistKind empty, penalty 0
  when no assist was used).
- `AssistInfo() string` — per kind `<kind>Token`, `<kind>PriceUgnot`,
  `<kind>Penalty` key=value pairs.
- `AssistCredit(addr string) string` — `kind=<kind>,day=<chainDay>` for
  today's unused credit; kind empty when none (never bought, consumed,
  or expired).

Render pages (gnoweb, path without leading slash): `""` home,
`leaderboard`, `pool`, `agents`, `replay/<entryId>`.

Transcript tokens: `L` Listen, `F` Flatter, `B10`/`B25`/`B50` Bribe
(10/25/50 gold from a 200-gold purse), `X` Bluff, `N` Name-drop,
`T` Threaten, final `G` Grab & Run (only with ≥1 lock open, no turn
consumed), and assist tokens (no turn consumed, each kind ≤1):
`E` extra (+1 Move, turn limit 9, -150), `U` undo (rewind to before the
last move; the only assist legal immediately after thrown out, -100),
`S` scout (info only, -50), `R` round (+7 Trust / -10 Suspicion,
clamped, may full-clear, -50), `I` insurance (thrown out banks
floor(openLoot/2); last call not covered, -100). A run is 8 moves
(9 with `E`) unless it ends early by grab, full clear, or thrown out
(suspicion 100); raw move tokens may reach limit+1 when `U` is present
(the undone move stays in the transcript). Assists are legal after the
final move but before grab/last-call closes the run. A full clear with
an assist still qualifies for epoch prizes at the penalized score.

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
  transcript replay, assist count/credit) happens before any state
  mutation in `SubmitRanked`; the credit is consumed in the same tx as
  the entry is stored, so a failed submission never burns a credit or
  the daily slot. `BuyAssist` validates kind, exact price, daily slot
  and one-credit rule before crediting the pool.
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
- **Pause** can only stop new ranked stakes and assist sales. It cannot
  freeze tips, settlement, claims, or sweeps, so the owner cannot trap
  prizes.
- **Assist credits** are keyed `addr|day|kind` in an AVL tree (bool:
  unused). They are not transferable, cannot be bought after today's
  ranked attempt or while paused, and expire at day end with no refund
  (the price already fed the pool). At most one unused credit per
  wallet per day, so a ranked run can carry at most one assist.

## Tests

```
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno fmt -w .
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno lint .
GNOROOT=$HOME/.gno/src ~/.gno/bin/gno test -v .
```

26 tests: engine vectors (full clear per keeper, grab banking, last call,
thrown out, repeat decay, tell bonus incl. 0-Trust consumption, Forgetful
decay, bribe tiers/purse/shared counter, invalid transcripts), exact-stake
enforcement (zero/under/over/wrong denom/multi-coin), one-ranked-per-day,
tip crediting/mismatch, name sanitization, epoch split math (1/2/3 winners,
dust, rollover, tie-break, same-wallet two shares, top-3 displacement),
claim deadline boundary + double-claim, sweep expiry + idempotence, pause
scope, views/Render, overflow-safe percentages, plus assists (engine
semantics incl. undo rescue / round full-clear / insurance, BuyAssist
exact-price + one-credit + expiry + pause rules, ranked one-assist +
matching-credit enforcement, CSV assist tail, assisted full-clear epoch
qualification) and the generated JS<->Gno parity vectors
(`parity_test.gno`, 80 vectors from `qa/vectors.json`). Attached coins
are simulated with `testing.SetContext` (user realm + `OriginSend`) and
`testing.IssueCoins` for claim payouts.
