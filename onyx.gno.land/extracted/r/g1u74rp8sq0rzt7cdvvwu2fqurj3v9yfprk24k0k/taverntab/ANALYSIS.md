# Tavern Tab — Data Analyst Report (v2, hackathon entry)

> **Role:** Data Analyst. **Date:** 2026-12-09. **Scope:** entry build
> (DESIGN.md v2, "Tavern Board"). The realm is NOT deployed to
> testnet/mainnet, nothing was registered, submitted, or deployed for
> the hackathon, and no live network was queried for this entry.
>
> **Sources (all local, all read 2026-12-09):**
> - `DESIGN.md` v2 (1,566 lines, "Tavern Tab" — one realm, many tabs;
>   §1.3 hardest part, §2.5 functions, §2.9 invariants I1–I12, §4.4
>   gated Onyx deploy, §9 [VERIFY] items)
> - `~/workspace/bounty-hunters/web3-knowledge/reference-gno-realm/ANALYSIS.md`
>   (v1, 438 lines — the validated local gas table + economics, carried
>   forward in §1.1 as the superseded baseline; the reference is NOT
>   modified)
> - `~/workspace/bounty-hunters/web3-knowledge/roles/data-analyst.md`
>   §F (tx-indexer recipe, retention criteria, GNOT snapshot)
> - `README.md` / `TOOLCHAIN.md` (entry copy — v1 E2E logs, Chains A/B)
> - `taverntab.gno` as it stands at time of writing: the mechanical
>   rename only (package `taverntab`, `gno.land/r/dev/taverntab`).
>   The v2 logic (`CreateEscrow`, per-deal getters, `ListOpenIDs`)
>   is NOT yet written — Backend builds it TDD per DESIGN §5. **Every
>   v2 gas/storage number in this report is therefore a measurement
>   plan + planning estimate, not a measurement.** Nothing below may
>   be quoted as a v2 measurement until §1.4/§1.5 runs it.
>
> **Toolchain:** gno v1.8.1, `gno = "0.9"`, chain id `dev` (gnodev)
> for all local figures. Demo price (coordinator-confirmed):
> **1,000,000 ugnot = 1 GNOT**, demo tab title **"Fix my landing
> page"**. Onyx seed tabs (coordinator decision, PM sign-off
> carried): (1) "Fix my landing page" 1 GNOT (demo tab); (2) "Design
> a logo for my café" 0.5 GNOT; (3) "Write a product launch post"
> 2 GNOT.
>
> **Endpoint liveness — NOT verified in this pass.** A read-only
> check of the Onyx tx-indexer endpoint was attempted and timed out
> at 60 s without returning (approval for the check expired
> unanswered); it was not retried. The retention recipe in §3 uses
> the endpoints as documented in `roles/data-analyst.md` §F.1 —
> treat them as documented, not live-verified, until the day-1
> reachability check in §3.6 runs (this is the same risk as
> HACKATHON-BUILD-LOG R2).

---

## 0. What changed v1 → v2, for the analyst

| v1 (reference, validated) | v2 (this entry) | Analyst consequence |
|---|---|---|
| One deal per realm deployment; `Initialize()` sets the single deal | One realm holds many deals ("tabs"); `CreateEscrow` pins a tab, `id` names it | Gas/storage is now **per deal**, not per deployment. The deploy cost (`addpkg`) is paid once; each tab costs its creator a `CreateEscrow` tx |
| `Initialize()` + realm-level globals | Removed. No `Initialize`, no globals; all state in `Deal` | The v1 gas table does **not** transfer (DESIGN §9). `Initialize` 2,542,004 gas has no v2 counterpart |
| Global getters (`Price()`, `Buyer()`, …) | Per-deal getters (`DealPrice(id)`, …) + `DealCount` / `NextID` / `OpenCount` / `DealExists` | New read surface to measure only in the `ListOpenIDs` sense (reads are qeval, not txs — §1.3) |
| No listing | `ListOpenIDs(offset, limit)` (MAX_SCAN = 500, limit ≤ 50) + `Render` capped at 20 open tabs | New measurement: list cost vs page size and vs board size — does the MAX_SCAN bound show up in the numbers? (§1.4.4) |
| One realm path per deal | One realm path for the whole board: `gno.land/r/dev/taverntab` local, `gno.land/r/<deployer-g1>/taverntab` on Onyx | Retention measurement gets **simpler**: one indexer query per metric, no per-instance aggregation (§3) |
| `openCount` did not exist | `openCount` counter, maintained incrementally (§2.4) | New question: is the counter's extra storage write measurable? (§1.4.3, §4) |
| Storage paid once per deployment (Initialize) | Storage paid per `CreateEscrow` (per deal) + per payout | **The** new economic number: per-deal storage cost in ugnot (§2.2). Who pays it is resolved in §2.2 |

---

## 1. Gas analysis

### 1.1 Two different "gas" numbers — do not mix them (carried from v1)

| Source | What it measures | Use it for |
|---|---|---|
| **E2E `GAS USED` (gnodev)** | Real on-chain tx cost of one realm call | Per-call gas — the authoritative numbers |
| **Unit-test `--- GAS:` lines** | Whole VM test execution incl. `resetState()`, harness setup, `revive` panic-catching, sequence enumeration | Test-suite cost only — **never quote as call cost** |

Proof they differ (v1): the simplest Initialize test reports GAS
9,186,760, while the same call on-chain costs 2,542,004 — the harness
figure is ~3.6× the real call. The v2 suite (DESIGN §5: 40 unit
tests + table tests + sequence enumeration incl. the new
cross-deal `TestCrossDealTwoSequences`) will produce new harness
numbers, larger than v1's 18.8B-gas suite total. Same rule applies:
harness gas is suite cost, never call cost.

### 1.2 The v1 local gas table — SUPERSEDED baseline (do not quote for v2)

Gas-wanted submitted for every call: 5,000,000. Gas fee submitted:
5,000 ugnot (flat). Identical values on Chains A and B
(deterministic — both runs agree to the gas). Toolchain gno v1.8.1,
chain id `dev`, 2026-12-09. Realm `gno.land/r/dev/escrow`
(reference build; the entry's v1 copy was `taverntab` by rename only).

| Call (v1) | GAS USED | Storage delta | Storage fee | TOTAL TX COST | Who pays |
|---|---|---|---|---|---|
| `Initialize` (deployer) | **2,542,004** | 217 bytes | 21,700 ugnot | **26,700 ugnot** | deployer |
| `Deposit` (buyer, exact price) | **2,507,270** | 0 bytes (no line printed) | 0 | 5,000 ugnot * | buyer |
| `Release` (buyer) | **3,075,310** | 5 bytes | 500 ugnot | **5,500 ugnot** | caller (buyer or arbiter) |
| `Refund` (arbiter) | **3,075,076** | 5 bytes | 500 ugnot | **5,500 ugnot** | caller (arbiter) |
| Plain bank send to realm (stray dust, 12,345 ugnot) | 932,617 | — | 0 | 5,000 ugnot * | sender |
| Rejected `Release` (double-release) | 1,242,254 | — | — | not printed | caller † |
| Rejected `Refund` (after Release) | 1,241,170 | — | — | not printed | caller † |
| Rejected `Refund` (double-refund) | 1,242,502 | — | — | not printed | caller † |
| Rejected `Release` (after Refund) | 1,242,532 | — | — | not printed | caller † |

\* No `TOTAL TX COST` line is printed for `Deposit` or the bank send;
5,000 ugnot is inferred (flat submitted gas fee + zero storage fee),
corroborated by the buyer reconciliation (v1 ANALYSIS §2.2, exact
match on both chains, all three sides).
† Failed txs print `GAS USED` but no `TOTAL TX COST` line, and no
balance was re-read after any rejected call — see §4 item 1.

**Why this table does not transfer to v2** (DESIGN §9 says so
explicitly, and the numbers confirm why):

- `Initialize` no longer exists. Its 2,542,004 gas has no v2
  counterpart — do not quote it for the entry, in the README or
  anywhere else. (The brief's 2,542,014 figure vs the logged
  2,542,004 — the 10-gas discrepancy — is moot in v2 for the same
  reason; it is retained as a v1 historical note in §4 item 2.)
- `Deposit` / `Release` / `Refund` gain an `id` parameter, a store
  lookup by `id`, per-deal field reads, and (Release/Refund) an
  `openCount--` write. Their v1 shapes (2.51M / 3.08M / 3.08M) are
  the closest available guide to the v2 shapes, not the v2 numbers.
- `CreateEscrow` is entirely new: validation (addresses, duplicate
  roles, price, title 1–80 chars), ID allocation, a `Deal` struct
  write, an `openCount++` write, and an `EscrowCreated` event with 6
  attributes. No v1 call does this work.
- The store implementation (§3.1: `avl.Tree` primary vs
  `map[int64]Deal` + `[]int64` fallback) changes the per-call work:
  an `avl` insert/lookup costs differently from a map insert/lookup.
  The measured `CreateEscrow` gas must be recorded **with the store
  choice** (Backend records it as a DESIGN amendment, §8.8).

**What the v1 table is still good for:** the fixed-overhead
decomposition (a plain bank send costs 932,617 gas; rejected calls
~1.24M — signature verification + ante handler + VM setup dominate,
the realm's own logic is the minority); the storage rate (100
ugnot/byte, verified exactly on two calls); the gas floor (1 ugnot /
1,000 gas); and the fee-payer pattern (storage is charged to the tx
sender — the fact §2.2 relies on).

### 1.3 v2 functions to measure (the full list)

| Function | Call type | Gas measured how | What to record |
|---|---|---|---|
| `addpkg` (deploy) | deploy tx | `gnokey maketx addpkg` output | GAS USED, storage delta (code bytes), TOTAL TX COST, `-max-deposit` consumed, realm address |
| `CreateEscrow` | `MsgCall` tx | `gnokey maketx call` output | GAS USED, storage delta + fee, TOTAL TX COST, caller balance before/after (§2.2 confirmation) |
| `Deposit(id)` | `MsgCall` tx, `-send <price>ugnot` | same | GAS USED, storage delta + fee, TOTAL TX COST |
| `Release(id)` | `MsgCall` tx | same | GAS USED, storage delta + fee, TOTAL TX COST |
| `Refund(id)` | `MsgCall` tx | same | GAS USED, storage delta + fee, TOTAL TX COST |
| `ListOpenIDs` | read (qeval) in production | `gnokey maketx call` once per board size (deliberate waste, §1.4.4) + qeval latency | GAS USED via tx; response time via qeval; result string |
| `Render` | read (gnoweb) | not tx-measured; verify output only | board renders, 20-tab cap, escaping (§5.1 #38–39 are QA's) |
| Rejected calls | `MsgCall` tx | balance before/after + GAS USED | GAS USED **and** whether the fee was deducted (§4 item 1) |
| Getters (`DealPrice(id)` etc.) | read (qeval) | not gas-measured | correctness only — qeval costs no gas |

Reads (`ListOpenIDs`, getters, `Render`) cost no gas in production
— they run through `vm/qeval`, not a transaction. Their gas is
measured only as a diagnostic (one `maketx call` per board size),
never as a user-facing cost.

### 1.4 Measurement plan — gnodev (local, runs first)

Runs on a fresh `gnodev .` (chain id `dev`, RPC
`http://localhost:26657`) as soon as the v2 realm compiles and QA's
create tests are green. Starting flags for every call (v1-verified
working values — DESIGN §4's `-gas-wanted 2000000 -gas-fee
2000ugnot` will fail v2 calls too: every v1 call exceeded 2,000,000
gas, and v2 calls do strictly more work):

```
-gas-wanted 5000000 -gas-fee 5000ugnot
```

Use `-simulate only` first if a call fails on gas, then size up from
the simulated figure — never guess downward.

**1.4.1 Setup (Terminal A: devnet; Terminal B: keys).**

```bash
export PATH="$PATH:$HOME/.gno/bin" GNOROOT="$HOME/.gno/src"
gnodev .                                   # Terminal A
gnokey add buyer; gnokey add seller; gnokey add arbiter   # Terminal B
gnokey list                                # note the three g1... addresses
```

**1.4.2 `CreateEscrow` — the new number (do it three times).**

```bash
# Before: record buyer balance
gnokey query bank/balances/<buyer-g1> -remote http://localhost:26657
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "CreateEscrow" \
  -args "<seller-g1>" -args "<arbiter-g1>" -args "1000000" -args "Fix my landing page" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote http://localhost:26657 buyer
# After: record buyer balance again + copy the FULL output
```

Record per call: `GAS WANTED`, `GAS USED`, storage-delta line
(bytes), storage-fee line, `TOTAL TX COST`, and the buyer balance
before/after (the balance delta must equal TOTAL TX COST — if it
does not, the storage-payer inference in §2.2 is wrong and the run
stops here). Repeat for the two remaining seed titles (0.5 GNOT /
2 GNOT, §2.4) — three `CreateEscrow` measurements give the first
read on whether title length moves the storage delta (20 vs 26 vs
27 chars).

**1.4.3 The deal lifecycle on one tab (tab #1, price 1 GNOT).**

```bash
# Deposit (buyer, exact price)
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Deposit" \
  -args "1" -send "1000000ugnot" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote http://localhost:26657 buyer
# Release (buyer)
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Release" \
  -args "1" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote http://localhost:26657 buyer
# Refund path on a second tab (arbiter): CreateEscrow #2 -> Deposit(2) -> Refund(2)
```

Record the same five fields per call. After each step, re-read the
board (`gnokey query vm/qeval --data "DealState(<id>)"`,
`"DealTotalPaid(<id>)"`, `"OpenCount()"`, `"ListOpenIDs(0, 10)"`)
and the three balances, and reconcile exactly as v1 §2.2 did — the
reconciliation is the check that the gas/storage numbers are real,
not just printed.

**1.4.4 `ListOpenIDs` vs board size (the MAX_SCAN check).**

`ListOpenIDs` is a read, so its production cost is zero gas — but
DESIGN §5.3 asks for its gas as evidence, and the MAX_SCAN bound
(I12) is only real if the cost does not grow with the board. Measure
it by calling it as a tx (one deliberate waste per board size) at
board sizes 0, 3, 50, and (if cheap to build) 500+ deals, each with
`ListOpenIDs(0, 10)` and `ListOpenIDs(0, 50)`:

```bash
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "ListOpenIDs" \
  -args "0" -args "10" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote http://localhost:26657 buyer
```

Record GAS USED at each board size. Expected shape (to be confirmed
or refuted): cost grows with the number of deals *examined* (up to
MAX_SCAN = 500), not with the board size beyond that — a board of
5,000 closed tabs must not cost more than a board of 500. If the
measured cost grows linearly past 500 examined deals, I12 is not
holding and the finding goes back to the System Analyst before
deploy. Also record qeval wall-time for the same calls (the
user-visible latency on gnoweb).

**1.4.5 Failed-tx fees (closes v1 §4 item 1 — do it on gnodev).**

```bash
gnokey query bank/balances/<buyer-g1> -remote http://localhost:26657   # before
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Release" \
  -args "1" -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev \
  -remote http://localhost:26657 buyer    # double-Release: must fail
gnokey query bank/balances/<buyer-g1> -remote http://localhost:26657   # after
```

If the balance dropped by exactly the submitted fee (5,000 ugnot),
failed txs charge the gas fee — the Cosmos-SDK ante-handler
convention, confirmed by measurement. If it did not drop, failed
txs are free on Gno and the v1 "could not verify" becomes a measured
"no fee on failure". Either way the item closes on gnodev; record
GAS USED for the rejected call too (v1: ~1.24M).

**1.4.6 The `openCount` storage question.** Compare the storage
delta of `Deposit(id)` (state flip only, `openCount` unchanged)
against `Release(id)` (state flip + `totalPaid` write +
`openCount--`). In v1 the pair was 0 bytes vs 5 bytes. In v2, if
`Deposit` still shows 0 bytes and `Release` shows more than 5, the
excess is the `openCount` write (plus the `Deal`-struct write shape
vs v1's globals). If both show 0, the counter's cost is below the
storage-delta resolution and is reported as "not measurable from tx
output" — the filetest `// Storage:` goldens (§4 item 5) are the
only finer instrument, and only if filetests unblock.

### 1.5 Measurement plan — Onyx testnet (after the PM-gated deploy)

Runs only after the QA gate PASS + PM gate (DESIGN §4.4). Same
commands as §1.4 with `-chainid onyx-1 -remote
https://rpc.onyx.testnets.gno.land:443` and the deployed realm path
`gno.land/r/<deployer-g1>/taverntab`. Record for every call: tx
hash, block height, GAS USED, storage delta + fee, TOTAL TX COST,
and the caller balance before/after (one `gnokey query
bank/balances` each side of each call — the balance delta is the
independent check on the printed TOTAL TX COST).

**1.5.1 Deploy (`addpkg`) — record the one-time cost.**

```bash
gnokey query bank/balances/<deployer-g1> -remote https://rpc.onyx.testnets.gno.land:443
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<deployer-g1>/taverntab" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -max-deposit 400000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <deployer-key-name>
# then: check https://gpas.latest.testnets.gno.land for the package verdict;
# browse https://onyx.testnets.gno.land/r/<deployer-g1>/taverntab
```

Record: GAS USED, code-storage bytes + fee, TOTAL TX COST, how
much of the 400,000-ugnot `-max-deposit` was actually consumed, the
realm address, and the deploy tx hash + block height. The
`-max-deposit` is a cap, not a charge — the consumed amount is the
number that goes in the README.

**1.5.2 Re-measure all four writes on Onyx.** `CreateEscrow` × 3
(the seed tabs, §2.4), `Deposit` / `Release` on the demo tab,
`Refund` on a second tab. Same five fields per call as §1.4. The
Onyx table replaces the gnodev table as the quotable one — gas
metering on `onyx-1` can differ from `dev`, and the README must
quote Onyx numbers for the live entry (HACKATHON-BUILD-LOG R7).
If any Onyx figure differs from gnodev by more than ~10%, flag it
explicitly rather than averaging the two — the difference itself is
a finding.

**1.5.3 Seed-tab creation costs.** The three seed-tab
`CreateEscrow` calls ARE the Onyx `CreateEscrow` measurements
(§1.5.2) — record them as such, with their tx hashes, so the seed
costs are measured, not estimated after the fact.

### 1.6 Planning estimates — NOT measured (sanity ranges only)

These exist so the measurements in §1.4/§1.5 have something to be
checked against. **None of these may be quoted as fact, in the
README or anywhere else.** If a measurement lands far outside its
range, the measurement is re-checked first — and if it stands, the
range was wrong, not the measurement.

| Figure | Planning range | Derivation (why this range) |
|---|---|---|
| `CreateEscrow` gas | 2,500,000–3,500,000 | v1 `Initialize` did comparable validation + first-write work for 2,542,004 gas; `CreateEscrow` adds title checks, string ops, a store insert, and a 6-attribute event |
| `CreateEscrow` storage fee | 15,000–22,000 ugnot (150–220 bytes × 100) | Anchor: v1 `Initialize` first-persisted 217 bytes for a comparable field set (4 addresses + price + state + totalPaid). A `Deal` is that shape plus a title string minus one address, plus store overhead (avl node or map entry + ID-slice entry) and the `nextID`/`openCount` counter writes |
| `CreateEscrow` TOTAL TX COST | 20,000–27,000 ugnot | 5,000 gas fee + storage range above |
| `Deposit(id)` gas | 2,500,000–2,800,000 | v1 `Deposit` 2,507,270 + a store lookup by `id` |
| `Release(id)` / `Refund(id)` gas | 3,100,000–3,400,000 | v1 3,075,310 / 3,075,076 + a store lookup + `openCount--` write |
| `ListOpenIDs` gas (via tx) | unknown — measure | No v1 analogue; the MAX_SCAN ladder (§1.4.4) is the measurement |
| `addpkg` deploy cost | unknown — measure | Code bytes × 100 ugnot + gas; the `-max-deposit` 400,000 cap is not the cost |

### 1.7 Fee structure (carried from v1 — re-check on Onyx)

- Gas floor: 1 ugnot per 1,000 gas. The submitted fee is flat
  5,000 ugnot per tx at `-gas-wanted 5000000` (fee ÷ gas-wanted =
  exactly the floor rate) — but the fee is charged on gas *wanted*,
  not gas *used*, so the floor-minimum fee per call is
  ceil(gas-used / 1,000). Tightening `-gas-wanted` to just above gas
  used (e.g. 3,500,000 for `Release`) with a matching floor-rate fee
  would roughly halve the gas fee per call. At the demo price the
  saving is ~0.002 GNOT per tx — negligible in money, but the
  README's blanket 5,000,000/5,000 values are a convenience, not an
  optimum. For a production board doing many tabs, size
  `gas-wanted` per function from the measured table instead.
- Storage: 100 ugnot per byte, charged **in addition to** the gas
  fee, to the tx sender (§2.2). `Deposit` in v1 cost no storage fee
  (0-byte delta); whether v2 `Deposit(id)` still costs none is a
  measurement (§1.4.6).
- DESIGN §4's example flags (`-gas-fee 2000ugnot -gas-wanted
  2000000`) are stale starting points carried from v1 §4 — every v1
  call exceeded 2,000,000 gas. Do not use them for v2 measurement
  runs; use §1.4's 5,000,000/5,000 and tighten from the measured
  table afterwards.

---

## 2. Escrow economics (v2)

### 2.1 Who pays what (per deal — the v2 shape)

| Step | Funds moved | Fee paid by | Fee components |
|---|---|---|---|
| `addpkg` deploy (once, whole board) | — (no funds move) | deployer | gas fee + code-storage deposit (measured §1.5.1) |
| `CreateEscrow` (per tab) | — (no funds move, I11) | creator (caller, who becomes buyer) | gas fee + per-deal storage deposit (§2.2) |
| `Deposit(id)` | buyer → realm, exactly `price[id]` | buyer | gas fee (+ storage fee if the delta is non-zero, §1.4.6) |
| `Release(id)` | realm → seller, exactly `price[id]` | caller (buyer or arbiter) | gas fee + storage fee |
| `Refund(id)` | realm → buyer, exactly `price[id]` | caller (arbiter) | gas fee + storage fee |
| Plain bank send to realm | sender → realm, any amount (stray dust) | sender | gas fee; the dust is stranded (§2.6) |

Rules carried from v1 (DESIGN §2.7, verified on v1 Chains A/B):
payouts send **exactly** `price[id]`, no fee or dust is skimmed;
the fee is always paid by the tx signer, never deducted from the
escrowed amount; the seller pays nothing; the arbiter pays only when
they are the caller. The escrowed amount itself is never consumed by
fees — fees are paid on top, by the signer, from their own balance.

### 2.2 Storage-deposit payer — [VERIFY] RESOLVED (by v1 evidence; confirm by measurement)

**Question (DESIGN §9):** who pays the storage deposit for a new
deal's state — the creating transaction's sender, or the deployer?
If the deployer, the demo economics change: tab creation would be
free to the creator and charged to the deployer, and the deployer
would be subsidising every junk tab on an open board.

**Answer: the creator (the `CreateEscrow` sender) pays, not the
deployer.** Resolved from the v1 E2E evidence — three data points,
all showing the storage fee charged to the transaction's sender:

| v1 call | Caller (= tx sender) | Storage fee | Who paid it |
|---|---|---|---|
| `Initialize` | deployer | 21,700 ugnot (217 bytes) | deployer, as the tx sender — TOTAL TX COST 26,700 on the deployer's tx |
| `Release` (Chain A) | buyer | 500 ugnot (5 bytes) | buyer, as the tx sender — TOTAL TX COST 5,500; buyer reconciliation exact |
| `Refund` (Chain B) | arbiter | 500 ugnot (5 bytes) | arbiter, as the tx sender — TOTAL TX COST 5,500 |

In all three cases the storage fee landed on the transaction's
sender, never on the deployer-as-bystander and never on the realm.
The deployer-pays scenario would require storage to be billed to
someone other than the tx sender — which directly contradicts the
`Release`/`Refund` data points, where the deployer was not the
sender and paid nothing. `CreateEscrow` is the same kind of call (a
sender-initiated state write), so its storage delta is charged to
its sender: the creator.

**Status: RESOLVED by inference from measured v1 evidence — but it
is an inference, not a direct `CreateEscrow` measurement.** The
confirmation is mandatory and cheap, and it is built into the plan:
§1.4.2 records the creator's balance before/after the first
`CreateEscrow` on gnodev. If the balance delta equals the printed
TOTAL TX COST (gas fee + storage), confirmed. If the storage
component appears anywhere else — or the balance delta does not
match — stop and report back to the coordinator immediately: the
demo script's "creating a tab costs the creator" line and the seed-tab
budget (§2.4) both depend on this.

**Implication for the demo:** creating a tab is NOT free. It costs
the creator a gas fee plus the per-deal storage deposit (planning
range 20,000–27,000 ugnot total, §1.6 — to be replaced by the
measured figure). At the GNOT snapshot (§2.5) that is roughly
$0.0008–$0.001: trivial money, but nonzero, and the demo script
must say so rather than promising free tab creation. The deployer
pays only the one-time `addpkg` cost; the board does not subsidise
creators, which is also why junk tabs cost their creator gas (§7's
accepted spam risk is priced, not free).

### 2.3 Full-deal cost model (formula — fill in measured numbers when §1.4/§1.5 land)

Per-deal friction (clean deal, no dust), in ugnot:

```
friction_release = CreateEscrow_total(creator) + Deposit_fee(buyer)
                 + Release_total(caller)
friction_refund  = CreateEscrow_total(creator) + Deposit_fee(buyer)
                 + Refund_total(caller)
```

Worked example with v1-shaped fees as placeholders (**estimate,
not a measurement** — the v1 per-call totals were 5,000 / 5,500
ugnot and `CreateEscrow` is planned at 20,000–27,000):

| Party / path | Sunk cost (planning estimate) | Notes |
|---|---|---|
| Creator (= buyer in the demo), Release path | ~30,000–38,000 ugnot (0.030–0.038 GNOT) | `CreateEscrow` ~20,000–27,000 + `Deposit` 5,000 + `Release` 5,500 |
| Creator (= buyer), Refund path | ~30,000–38,000 ugnot | same shape; `Refund` fee is the arbiter's, not the buyer's — buyer pays only `CreateEscrow` + `Deposit` ≈ 25,000–32,000 |
| Seller, either path | 0 | Receives exactly `price[id]` on Release; untouched on Refund |
| Arbiter | 0, or ~5,500 if they call `Refund` (or `Release`) | Fee only when they sign a payout tx |
| Deployer | one-time `addpkg` cost only (measured §1.5.1) | No per-deal cost — the deployer is not a party to any tab |

Compare v1: a clean Release-path deal cost 42,200 ugnot total
(15,500 buyer + 26,700 deployer, 4.22% of the 1 GNOT price),
dominated by the deployer's one-time `Initialize` storage fee.
In v2 the same 4.22%-scale friction is reallocated: the per-deal
storage moves from the deployer's `Initialize` to the creator's
`CreateEscrow`, and the deployer's cost is amortised over all tabs
on the board. The **percentage shape is unchanged** (fixed fees,
not proportional ones): at a 10,000-ugnot price the same fixed fees
would exceed the deal. That is the number that matters for the
README's "when is a tab worth it" line — a tab's price should be
at least ~10× its creation cost, i.e. ≳ 200,000–270,000 ugnot
(0.2–0.27 GNOT) at planning-range fees, or the fees dominate the
deal. All three seed tabs (0.5 / 1 / 2 GNOT) clear that bar
comfortably.

### 2.4 Seed-tab economics (Onyx, at deploy time)

| Seed tab | Price | Creator pays | Funder pays |
|---|---|---|---|
| "Fix my landing page" (demo tab) | 1,000,000 ugnot (1 GNOT) | `CreateEscrow` total (measured §1.5.3) | `Deposit` fee + 1,000,000 ugnot locked in the realm until settled |
| "Design a logo for my café" | 500,000 ugnot (0.5 GNOT) | `CreateEscrow` total | — (left `Created`, unfunded, so the board shows an open tab) |
| "Write a product launch post" | 2,000,000 ugnot (2 GNOT) | `CreateEscrow` total | — (left `Created`) |

- Whoever creates the seed tabs pays their creation costs. If the
  deployer creates all three (the expected case), the deployer's
  seed outlay is 3 × `CreateEscrow` total + 1,000,000 ugnot funding
  the demo tab + its `Deposit` fee. Planning-range total:
  ~1,065,000–1,086,000 ugnot (~1.07 GNOT) — replace with measured
  figures after §1.5.3.
- **The funded 1 GNOT is recoverable.** The demo tab's arbiter must
  be a team-controlled key: after the demo, the arbiter calls
  `Refund(id)` (or the buyer calls `Release(id)` to a team
  seller) and the 1 GNOT returns. If the seed tabs' arbiter were an
  uncontrolled address, the demo funds could be stranded in
  `Funded` forever (no timeout, §7). The arbiter key choice is a
  Backend/PM action at seed time, recorded in the README.
- The two unfunded seed tabs cost only their creation txs and sit
  in `Created` — visible, honest, and free to leave there (they are
  real open tabs a judge can fund).

### 2.5 Fiat conversion (illustration only)

GNOT snapshot: **~$0.0375/GNOT, ~$12.4M market cap, ~$50.0M FDV,
max supply 1,333,000,000** — 8 Dec 2026 snapshot from
`roles/data-analyst.md` §F8 (CoinGecko-derived via Crypheat).
Circulating supply is **not** quoted (two conflicting figures:
~331M vs 197.3M — see §F8). At that price, the v1 whole-deal
friction of 42,200 ugnot is ~$0.0016, and a v2 `CreateEscrow` at
planning range (20,000–27,000 ugnot) is ~$0.0008–$0.001. These are
illustrations, not quotes: **re-stamp the GNOT price on the day of
each measurement** (Onyx §1.5) and date every fiat figure with its
price date. Never present a fiat fee without its price source +
date.

### 2.6 Stray dust in v2 (aggregate form — I8)

Carried from v1 Chain A (verified): a 12,345-ugnot bank send to the
realm arrived fine, changed no state, was never counted toward the
price, and was never paid out (realm retained exactly 12,345 after
`Release`). In v2 the same holds per deal, and the aggregate form
is I8: realm bank balance `≥ Σ price[i]` over `Funded` deals — the
`≥` (not `==`) is the dust allowance. There is deliberately no sweep
function (§7): stray dust stays locked in the realm and is visible
as the gap between the realm balance and the sum of `Funded`
prices. The retention recipe (§3.5) uses that gap as a cross-check.

---

## 3. Measurement recipe — retention criteria for THIS realm (v2)

Applies `roles/data-analyst.md` §F (F.1–F.4) specifically to
Tavern Tab. Thresholds from §F.2: **Month 3 — 50 unique addresses,
500 direct-call txs, 20 MAU; Month 6 — 100 unique addresses, 1,500
direct-call txs, 50 MAU** (plus still-live on mainnet, ≥1
release/month, ≥1 other project importing/using it, community
200/500 followers, ≥2 public updates/month — the last three are not
measurable from the indexer).

**v2 simplification vs v1:** v1 was one realm per deal, so metrics
had to be aggregated across every deployed escrow instance (same
code, different `<g1-address>` paths). **v2 is one realm path for
the whole board** — every metric below is a single query against
one `pkg_path`. The per-deal breakdown comes from the `func`
field and the event attributes, not from separate paths.

Realm path (Onyx, after the gated deploy):
`gno.land/r/<deployer-g1-address>/taverntab`. Local:
`gno.land/r/dev/taverntab`. Mainnet (at the retention checkpoints):
`gno.land/r/<mainnet-deployer-g1>/taverntab` — the path changes on
mainnet redeploy; record the live path in the checkpoint file.

Endpoints (documented in §F.1 — **liveness NOT re-verified this
pass**, §3.6): Onyx `https://indexer.onyx.testnets.gno.land/graphql`,
mainnet `https://indexer.gno.land/graphql`, no-key Nodely mirror
`https://gno.nodely.dev/graphql/query` (5 req/s/IP, full history
from block 1). Always scope by `block_height` — there is no result
limit.

### 3.1 What counts and what does not

| Rule | Counts | Does not count |
|---|---|---|
| Direct call | A tx whose own `MsgCall.pkg_path` equals the realm path | A tx that calls realm A which internally calls this realm (its tx messages list only the call to A) |
| Success | `success = true` only | `success = false` — a panicked double-`Release` is not usage |
| Function | `CreateEscrow`, `Deposit`, `Release`, `Refund` (the four writes) | Plain bank sends to the realm address (stray dust — not a `MsgCall`); `MsgRun` script calls (they panic on the `IsUserCall` guard, so `success = false` excludes them automatically) |
| Caller | `MsgCall.caller` (the `g1…` signer) | The deployer's `addpkg` (not a `MsgCall` to the realm); `init` (not a tx) |
| Team wallets | — | **Excluded by the list in §3.3** (deployer, seed-tab creators/funders, test keys). Team-funded wallets do not count as users, ever |
| Judges / strangers | Count — they are real external users | — |

**Unique addresses** = `COUNT(DISTINCT MsgCall.caller)` over the
counted set (cumulative to the checkpoint; also report the window
figure). **MAU** = distinct callers with ≥1 successful direct call
in a calendar month. **Direct-call txs** = distinct tx hashes in the
counted set. Report the repeat-caller ratio alongside MAU (callers
active in ≥2 months ÷ MAU) — distinct-address counts are an upper
bound on humans (one person, many `g1…` addresses; sybil caveat
from §F.4), so MAU + repeat ratio is the honest retention signal,
not raw uniques. The judges' exact counting code is not public
(§F.5) — this recipe is the defensible reading, not the official
one; confirm with the organisers before reporting a checkpoint
number as final.

### 3.2 Exact queries (run against the indexer for the live realm path)

Substitute `<REALM>` with the live path (e.g.
`gno.land/r/<deployer-g1>/taverntab`) and `<H0>` / `<H1>` with the
block-height window (see §3.2.5 for how to find month boundaries).
Field names follow the documented shape in §F.4 (`getTransactions`,
`where` filters, `messages.value.MsgCall`, `block_height`,
`success`); **confirm them against the live schema by
introspection at first run** (§3.2.6) — if a field name differs,
the introspected name wins and this recipe is amended.

**3.2.1 All direct-call txs in a window (the base set — everything
else derives from it).**

```graphql
{
  getTransactions(where: {
    block_height: { gt: <H0>, lte: <H1> }
    success: { eq: true }
    messages: { value: { MsgCall: { pkg_path: { eq: "<REALM>" } } } }
  }) {
    hash block_height success
    messages { value { ... on MsgCall { caller pkg_path func } } }
  }
}
```

Count distinct `hash` → direct-call txs for the window. Collect
`caller` per tx → the caller set. Paginate by `block_height`
windows if the result is large (no result limit exists, so slice
the window, never assume one response holds everything).

**3.2.2 Per-function breakdown (who does what).**

Same query as 3.2.1 with an added `func` filter, once per function:

```graphql
messages: { value: { MsgCall: {
  pkg_path: { eq: "<REALM>" }
  func: { eq: "CreateEscrow" }
} } }
```

Run for `CreateEscrow` (creators), `Deposit` (funders),
`Release` + `Refund` (resolvers). Report each function's tx count
and its distinct callers separately — "users" split into creators
vs funders vs resolvers is a stronger story than one blended
number, and it is how a judge sees whether the board is used
end-to-end (create → fund → settle) or only created and abandoned.

**3.2.3 Unique addresses (cumulative to the checkpoint).**

Run 3.2.1 with `<H0>` = the deploy block height (record it at
deploy time, §1.5.1) and `<H1>` = the checkpoint block height.
`COUNT(DISTINCT caller)` over the result, **minus the exclusion
list (§3.3)**. Report both the raw distinct count and the
excluded-team count — the difference is auditable, not hidden.

**3.2.4 MAU (calendar month).**

Run 3.2.1 with `<H0>` / `<H1>` = the month's boundary block
heights (§3.2.5). Distinct callers in that month, minus the
exclusion list. Repeat-caller ratio: callers appearing in ≥2
months' sets ÷ that month's MAU.

**3.2.5 Month-boundary block heights.** The indexer has no
"month" filter — months are block-height windows. At each
checkpoint: query `getBlocks` ordered by height and find the first
block with timestamp ≥ 00:00 UTC on the 1st of the month (confirm
the timestamp field name by introspection, §3.2.6). Record the
boundary heights in the checkpoint file — the next month's query
reuses them, so windows never overlap or gap. If the timestamp
field is not queryable, fall back to: record the current head height
at 00:00 UTC on the 1st (via a dated `getBlocks` head query) and
use that as the boundary.

**3.2.6 Schema check (first run, before any checkpoint number is
reported).**

```graphql
{ __schema { queryType { fields { name } } } }
```

Confirm `getTransactions`, `getBlocks`, and the `where`-filter
field names (`block_height`, `success`, `messages.value.MsgCall`,
`pkg_path`, `func`, `caller`) exist as written here. If any name
differs, amend this section with the real name — do not silently
rewrite the queries.

### 3.3 Exclusion list — team wallets do not count

Maintain `retention-exclusions.json` in the entry workspace (NOT
in the public repo — it contains team addresses; the checkpoint
report states only how many addresses were excluded and why, not
the addresses themselves... in practice the addresses are public
on-chain anyway, so the file may be published if the PM prefers
full auditability — PM decides):

| Address (role) | Reason excluded | Excluded from |
|---|---|---|
| Deployer `g1…` (record at deploy, §1.5.1) | Deployed the realm; `addpkg` is not usage, and any seed-tab call they make is team activity | All counts |
| Seed-tab creator(s) (record at seed time, §1.5.3) | Created the 3 seed tabs (§2.4) | `CreateEscrow` counts for those 3 txs; their other calls count normally only if they are genuine use (they are not — exclude the address entirely) |
| Demo-tab funder (if not the deployer) | Funded the demo tab with team money | `Deposit` counts for that tab; exclude the address entirely for cleanliness |
| QA/Backend test keys (gnodev + Onyx test keys) | Test traffic | All counts on Onyx (test keys must never be used on mainnet) |
| Arbiter key for the seed tabs | Team-controlled recovery key (§2.4) | `Release`/`Refund` counts for the seed tabs; exclude the address entirely |

Rule: **an excluded address contributes zero to every metric** —
it is removed from the caller set before counting, not subtracted
after. Judges, hackathon visitors, and strangers who create/fund/
settle tabs count in full. If a team member later uses the board
as a genuine user with a fresh wallet, that wallet counts — the
exclusion is per address, not per person, and the sybil caveat
(§3.1) is stated in the report either way.

### 3.4 Threshold tracker (fill in at each checkpoint)

| Criterion | Month 3 target | Month 6 target | Current (pre-deploy) |
|---|---|---|---|
| Realm live on mainnet | yes | yes | No — not deployed anywhere yet |
| Releases / mainnet deploys | ≥1 / month | ≥1 / month | 0 |
| Unique addresses (cumulative) | 50 | 100 | 0 |
| Direct-call txs (cumulative) | 500 | 1,500 | 0 |
| MAU | 20 | 50 | 0 |
| Adopted by another project | ≥1 | ≥1 | 0 |
| Community followers | 200 | 500 | 0 |
| Public updates | ≥2 / month | ≥2 / month | 0 |

The on-chain rows are the ones this recipe measures. The
off-chain rows (adoption, followers, updates) are PM-tracked, not
indexer-tracked.

### 3.5 Cross-checks (every checkpoint runs all three)

1. **Gnoscan** (https://gnoscan.io): realm page tx list + Monthly
   Active Accounts graph, against the indexer totals. A mismatch
   means a query is wrong (usually a window or a `success` filter),
   not that the chain disagrees with itself — find the query bug
   before reporting.
2. **On-chain state via `vm/qeval`** (no indexer): `DealCount()`,
   `OpenCount()`, `ListOpenIDs(0, 50)`, and per-deal
   `DealTotalPaid(id)` / `DealStateName(id)`. Consistency checks:
   `DealCount()` == number of successful `CreateEscrow` txs;
   `OpenCount()` == deals in `Created`/`Funded`;
   `Σ DealTotalPaid(id)` == total ever paid out (== `Σ price` over
   terminal deals, I8). A completed deal is a deal with
   `DealTotalPaid(id) == DealPrice(id)` — count completed deals as
   a secondary activity signal (it is not a retention criterion,
   but it is the "did anyone actually settle" number).
3. **Realm balance vs Σ Funded prices** (I8): `gnokey query
   bank/balances/<realm-g1>` must be `≥ Σ price[i]` over `Funded`
   deals; the excess is stray dust (§2.6). If the balance is ever
   *below* that sum, I8 is broken and the finding goes to the
   System Analyst before anything else is reported.

### 3.6 Endpoint status + reporting cadence

- **Endpoint liveness (open):** the Onyx indexer, mainnet indexer,
  and Nodely mirror endpoints in §F.1 were **not** re-verified in
  this pass (attempted check timed out, see header). Day-1 action
  (Backend/PM, already tracked as HACKATHON-BUILD-LOG R2): run the
  §3.2.6 introspection query against all three endpoints and record
  which respond. If the official Onyx indexer does not respond, the
  Nodely mirror is the fallback for Onyx history only if it indexes
  `onyx-1` — verify that too, do not assume it.
- **Cadence:** at each monthly checkpoint (months 1–6), run §3.2.1–
  §3.2.4, save the raw JSON responses in the entry workspace
  (`hidden_files/` or the retention log — PM decides the exact
  location), and write a one-page checkpoint note: window block
  heights, raw counts, exclusion-adjusted counts, MAU + repeat
  ratio, per-function breakdown, and the three cross-checks (§3.5)
  with their results. Archive the note with the checkpoint — the
  retention prize is judged months after the hackathon, and a
  number without its window, its exclusions, and its raw data is
  not auditable.

---

## 4. What could NOT be verified — v1's 8 items, v2 status

| # | v1 item | v2 status | Closes how / when |
|---|---|---|---|
| 1 | **Failed-tx fees.** No `TOTAL TX COST` line and no balance re-read after any rejected call. | **CLOSABLE on gnodev** — planned §1.4.5. Balance before/after a double-`Release` decides it: drop of exactly the submitted fee = fee charged on failure; no drop = failed txs are free on Gno. Either answer closes the item. | First gnodev E2E run |
| 2 | **The 10-gas Initialize discrepancy.** Brief said 2,542,014; both E2E chains logged 2,542,004. | **MOOT in v2.** `Initialize` no longer exists, so the number has no v2 counterpart. Retained here as a v1 historical note only. Do not carry the 2,542,014 figure into any v2 doc. | — (closed by removal) |
| 3 | **Release vs Refund 234-gas delta** (3,075,310 vs 3,075,076, same shape, no visible cause). | **RE-MEASURABLE in v2.** `Release(id)` vs `Refund(id)` gas on gnodev (§1.4.3) and Onyx (§1.5.2). If a ~234-gas delta persists, it is a real structural difference between the two payout paths (note it, do not explain it away); if it vanishes, it was v1-specific. 0.008% either way — immaterial, but the re-measurement is free since both calls are measured anyway. | First gnodev E2E run; confirmed on Onyx |
| 4 | **`totalPaid`'s isolated storage cost.** The 5-byte Release/Refund delta covers the state flip and the `totalPaid` write jointly; the split cannot be derived from tx logs. | **STAYS OPEN in v2, demoted.** The joint-write problem is unchanged (`Release` writes state + `totalPaid` + `openCount` jointly). The finer instrument is the filetest `// Storage:` goldens (item 5) — only if filetests unblock. The more important v2 number is the per-deal `CreateEscrow` storage (§1.4.2), which the plan does measure. Do not present any split of the payout storage delta as fact. | Only if filetests unblock |
| 5 | **Filetest `// Gas:` / `// Storage:` goldens.** The filetest never executed (setup failure against the mainnet RPC, 0 gas). | **STAYS OPEN.** Blocked on this VM (DESIGN §5.0 (f): the runner tries to download the realm from the mainnet RPC and fails on TLS through the egress proxy). QA checks once whether the blocker cleared; the unit suite is the gate either way. If it clears, the filetest goldens become the second gas source (and the only fine-grained storage source, item 4). | QA re-check; no date promised |
| 6 | **Testnet/mainnet gas.** All v1 figures are gnodev-local. | **CLOSABLE on Onyx** — this is the whole point of §1.5. The Onyx table replaces the gnodev table as the quotable one for the live entry. Mainnet gas stays unmeasured until a mainnet deploy exists (retention phase, not the hackathon). | Gated Onyx deploy (§4.4) |
| 7 | **GNOT fiat value of fees.** No live fiat conversion verified. | **CLOSABLE any time** — re-stamp the GNOT price on the day of each measurement (§2.5). The 8 Dec 2026 snapshot (~$0.0375) is the current stamp; every fiat figure carries its price date. | Each measurement run |
| 8 | **Unit-test GAS lines as call costs.** Deliberately not used (§1.1) — harness execution, ~3.6× overstatement. | **STAYS A STANDING RULE.** The v2 suite will produce new harness numbers (larger than v1's — cross-deal enumeration is bigger). They are suite cost, never call cost. Any doc quoting a `--- GAS:` line as a per-call figure is wrong on its face. | Permanent |

**New v2 [VERIFY] items (from DESIGN §9 — the analyst owns the measurement half):**

| Item | Question | How it closes |
|---|---|---|
| V1 | `CreateEscrow` gas + per-deal storage cost (ugnot) | §1.4.2 (gnodev) → §1.5.2/§1.5.3 (Onyx). The single most important v2 number. |
| V2 | Storage-deposit payer: creator vs deployer | **RESOLVED by v1 evidence (§2.2)** — creator pays. Confirmation: §1.4.2 balance check. If the confirmation contradicts the inference, report to the coordinator immediately. |
| V3 | `ListOpenIDs` gas vs page size and vs board size (does MAX_SCAN show up?) | §1.4.4 ladder (boards of 0 / 3 / 50 / 500+). |
| V4 | Is `openCount`'s extra storage write measurable? | §1.4.6 (Deposit 0-byte vs Release N-byte comparison). If not measurable from tx output, say so — do not invent a split. |
| V5 | Store choice effect on gas (`avl.Tree` vs `map + []int64` fallback) | Record the store choice with every measurement (§1.2). If Backend switches stores mid-build, re-measure `CreateEscrow` — the numbers do not carry across stores. |
| V6 | `addpkg` deploy cost on Onyx (gas + code storage + `-max-deposit` consumed) | §1.5.1. The `-max-deposit` 400,000 cap is not the cost. |
| V7 | Tx-indexer endpoint liveness + schema field names | §3.2.6 + §3.6 day-1 check. Not verified this pass. |
| V8 | `CreateEscrow` return-value surfacing (`gnokey` / Adena) | Backend/QA confirm; Frontend contract does not depend on it (`NextID() - 1` is the contract, DESIGN §2.5). Analyst note only: if the return value surfaces, the demo script may cite it — otherwise it must not. |

---

## 5. README-ready numbers (honest table — source + date for each)

Copy this table into the README. **Do not copy a "TBD" row as a
number, and do not copy a v1 row without its "v1 — superseded"
label.**

| Figure | Value | Source | Date | Status |
|---|---|---|---|---|
| `Deposit` gas (v1 shape) | 2,507,270 | gnodev E2E, Chains A+B (reference build) | 9 Dec 2026 | **v1 baseline — superseded; v2 `Deposit(id)` TBD (§1.4.3)** |
| `Release` gas (v1 shape) | 3,075,310 | gnodev E2E, Chains A+B | 9 Dec 2026 | **v1 baseline — superseded; v2 `Release(id)` TBD** |
| `Refund` gas (v1 shape) | 3,075,076 | gnodev E2E, Chains A+B | 9 Dec 2026 | **v1 baseline — superseded; v2 `Refund(id)` TBD** |
| `Initialize` gas | 2,542,004 | gnodev E2E, Chains A+B | 9 Dec 2026 | **v1 only — function removed in v2; do not quote for the entry** |
| `CreateEscrow` gas | TBD | §1.4.2 (gnodev) → §1.5.2 (Onyx) | — | Not yet measured (v2 realm not yet written) |
| `CreateEscrow` storage fee | TBD (planning range 15,000–22,000 ugnot, §1.6) | §1.4.2 | — | Not yet measured |
| `ListOpenIDs` gas | TBD | §1.4.4 ladder | — | Not yet measured; read path is qeval (no gas in production) |
| `addpkg` deploy cost (Onyx) | TBD | §1.5.1 | — | Not yet deployed (PM-gated) |
| Storage rate | 100 ugnot / byte | Gno docs + v1-verified exactly (217 B → 21,700; 5 B → 500) | 9 Dec 2026 | Confirmed local; re-check on Onyx (§1.5) |
| Gas floor | 1 ugnot / 1,000 gas | Gno docs + v1-verified | 9 Dec 2026 | Confirmed local; re-check on Onyx |
| Working flags (measurement runs) | `-gas-wanted 5000000 -gas-fee 5000ugnot` | v1-verified on both chains | 9 Dec 2026 | Starting point for v2 runs; tighten from the measured table |
| Clean-deal friction (v1) | 42,200 ugnot (4.22% of 1 GNOT) | v1 reconciliation, exact on both chains | 9 Dec 2026 | **v1 shape — v2 formula in §2.3, total TBD once `CreateEscrow` is measured** |
| Who pays per-deal storage | The creator (tx sender), not the deployer | v1 evidence (§2.2) + DESIGN §9 | 9 Dec 2026 | Resolved by inference; confirm by measurement §1.4.2 |
| Demo price / title | 1 GNOT (1,000,000 ugnot) / "Fix my landing page" | Coordinator-confirmed | 9 Dec 2026 | Confirmed |
| Seed tabs (Onyx) | 1 / 0.5 / 2 GNOT | Coordinator decision, PM sign-off carried | 9 Dec 2026 | Confirmed; creation costs TBD (§1.5.3) |
| GNOT price | ~$0.0375 | Crypheat / CoinGecko-derived (§F8) | 8 Dec 2026 snapshot | Illustration only; re-stamp at each measurement |
| Retention targets | 50 uniques / 500 txs / 20 MAU (mo. 3); 100 / 1,500 / 50 (mo. 6) | Hackathon listing via §F.2 | 9 Dec 2026 | Targets, not results — current: 0 (not deployed) |

---

## Appendix — v1 reconciliation (carried, not re-litigated)

The v1 buyer reconciliation checked out exactly on both chains, all
three sides (buyer, seller, realm), and is the reason the v1 fee
figures above are trusted as a baseline: Chain A buyer
10,000,000,000,000 → 9,999,998,972,155 = −1,000,000 deposit −12,345
stray −3×5,000 gas fees −500 Release storage fee (delta 1,027,845,
exact match); Chain B buyer net −5,000 ugnot over the full Refund
path (only the Deposit gas fee). The v2 reconciliation (§1.4.3) must
meet the same standard — an exact match on all three sides, or the
measurement run is not accepted.
