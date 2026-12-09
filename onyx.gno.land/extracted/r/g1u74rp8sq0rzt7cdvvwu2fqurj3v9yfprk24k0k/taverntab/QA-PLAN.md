# QA Test Plan — Tavern Tab (Gnome Tavern Hackathon, Gno.land)

> **Entry name: "Tavern Tab"** (coordinator decision D1, 2026-12-09 07:53 WIB).
> Renamed from "Tavern Escrow": a live Onyx realm named TavernEscrow already
> exists, so shipping under the same name risks a creativity hit and judge
> confusion. "Tavern Tab" has no "Gno" prefix, is distinct from
> TavernEscrow / TavernLedger / TavernOdds / GnoTab, and fits the escrow
> semantics (a tab settled at the end).
>
> **Status:** Phase 1 — baseline verified green, plan written. Phase 2 starts
> only when the coordinator forwards the System Analyst's approved extension
> design + the Backend's implementation.
>
> **Scope:** this plan covers the entry workspace
> `~/workspace/bounty-hunters/gnome-tavern/` — the validated escrow core
> (one realm, one fixed-price deal: buyer / seller / arbiter,
> `Initialize` → `Deposit` → `Release` / `Refund`) PLUS the extension the
> System Analyst designs. Nothing in this plan authorises a deploy, a
> submission, mainnet use, spending, or external contact. QA never edits
> production code (`escrow.gno`, frontend `src/`) — tests + test docs only.
> QA never deploys anything.
>
> **Sources:** `~/workspace/bounty-hunters/web3-knowledge/` — `roles/qa.md`
> (esp. §6 Gno testing + §6.5 pre-deploy checklist), `testing.md`,
> reference `DESIGN.md` §2 (spec, panic strings §2.6), §2.9 (invariants
> I1–I6), §5 (test plan). Toolchain: gno v1.8.1, `GNOROOT="$HOME/.gno/src"`.

## 0. Phase 1 baseline — verified by QA re-run (2026-12-09, this workspace)

Independently re-run by QA, not taken from the reference build log:

| Check | Command | Result |
|---|---|---|
| Unit suite | `gno test -v .` (gno v1.8.1) | **28/28 PASS, 0 FAIL** (47.14 s; recount run: 28 PASS / 0 FAIL) |
| Format | `gno fmt -diff .` | clean, exit 0 |
| Lint | `gno lint .` | clean, exit 0 |
| Frontend typecheck | `npm run typecheck` (`tsc -b --noEmit`) | PASS, exit 0 |
| Frontend build | `npx vite build` | PASS, built in 39.52 s, exit 0 |
| Entry vs reference diff | `diff -rq` | identical except reference-only build artifacts (`frontend/dist/`, `node_modules/`, `tsconfig.tsbuildinfo`) |

Two notes on the baseline:

- **Stale header fixed by QA (test-doc fix, allowed).** `escrow_test.gno`
  header `[VERIFY]` (b) and two `FINDING` notes said
  `TestDepositRejectsBeforeInitialize` and `TestCallsRejectBeforeInitialize`
  were "LEFT FAILING". They pass: Backend had already reordered the guards
  to state-before-role in `escrow.gno` ("fix 2026-12-09, QA gate FAIL 26/28
  -> state-before-role") and the header was never updated. The header and
  both notes now read RESOLVED, with the mechanism recorded. Post-edit
  re-run: `gno fmt -diff` clean, `gno test .` ok.
- **One transient frontend flake, re-verified green.** The first bare
  `npx tsc --noEmit` run reported `TS2305: Module '"./lib/wallet"' has no
  exported member 'ensureDevNetwork'` (exit 2); the project's own
  `npm run typecheck` passed in the same session, and a bare-`tsc` re-run
  passed too (exit 0). Current source imports `ensureActiveNetwork`,
  which `wallet.ts` exports; no `ensureDevNetwork` string remains in
  `src/`. Most likely cause: a concurrent Frontend-agent edit racing the
  first invocation (file mtimes 00:54:30–00:54:42 UTC, run ~00:55 UTC).
  Recorded as a flake, not a defect. Phase 2 re-runs typecheck + build
  and treats any recurrence as a real failure, not a flake.

## 1. Test layers

`gno test` has **no `-cover` and no fuzz**; filetests are **BLOCKED on
v1.8.1** (init deployer is `""`, `SetRealm` has no effect in filetest
`main`). So the Foundry pyramid (unit → fuzz → invariant → fork → E2E)
is translated to Gno as below. No layer is redundant — each proves
something the others cannot (DESIGN §5.3 table).

### Layer 1 — Unit tests (`escrow_test.gno`, `gno test -v .`)

- One test per function × success path, plus one per panic path.
- Every rejection test asserts the **exact panic string** (DESIGN §2.6)
  via `revive()`-based `assertAborts` for crossing calls
  (`Initialize`/`Deposit`/`Release`/`Refund`) and plain
  `defer`/`recover` for plain functions (`Render`, getters) — using the
  wrong catcher is a harness bug, not a pass.
- Named actors only (`buyer`/`seller`/`arbiter`/`stranger`/`deployer`
  as `address("g1...")` literals); never test only as the deployer.
- Every test starts with `resetState()` — package vars are shared
  across tests like on-chain state across transactions; no test may
  depend on execution order.
- `testing.SetRealm` is called inline in the test body (or a plain
  helper taking `cur`) — **never inside a `revive()` closure** (v1.8.1
  frame quirk, proven on the first run).
- Envelope hygiene: `testing.SetOriginSend(...)` before the call,
  reset to empty after, so no later call inherits a stale send.

### Layer 2 — Table-driven edge values (replaces fuzz)

One table test per amount-sensitive function over
`{0, 1, price-1, price, price+1, maxInt64}` and, for the envelope,
`{wrong denom, two coins, empty envelope}`:

- `TestDepositAmountTable` — success iff amount `== price` (denom
  `ugnot`, single coin); panic otherwise.
- `TestInitializePriceTable` — success iff `price > 0`.
- Extension functions get their own table test over the same edge
  set, extended with the extension's own boundary values (e.g.
  milestone index 0 / last / last+1, deadline ±1 block). **New
  amount-like inputs without a table test = gate failure.**

### Layer 3 — Exhaustive small-sequence enumeration (replaces invariant fuzz)

No stateful fuzz engine exists for Gno, so sequences are enumerated
exhaustively at small depth instead of sampled randomly:

- `TestAllTwoCallSequences` — every ordered pair from
  `{Deposit, Release, Refund}` × `{buyer, seller, arbiter, stranger}`
  (valid `Initialize` first, exact-value deposit where applicable),
  asserting after each call: `totalPaid <= price`,
  `totalPaid == price` iff terminal, state ∈ {0..4}, no successful
  payout from a terminal state.
- `TestAllThreeCallSequences` — depth 3 over the sequences that can
  still move state (deposit→release→*, deposit→refund→*, double-call
  cases). If the extension grows the cross product, enumerate all
  sequences of *distinct* functions × the two interesting callers per
  function and record the pruning rule in the test header — never
  silently shrink the space.
- `checkInvariants()` (I1/I5) + `checkRolesAndPrice()` run after every
  sequence step. A sequence test that only asserts the final state is
  a weak test: the invariant must hold **after each step**.
- Extension: every new state-changing function joins the enumeration
  alphabet; every new state joins the post-step assertion set.

### Layer 4 — Adversarial / regression units

- **`TestDepositRejectsMsgRunCaller` (B05 regression, DESIGN §5.1 #13).**
  A code-realm caller (`testing.NewCodeRealm("gno.land/r/evil/proxy")`,
  the ephemeral `MsgRun` shape) with `OriginSend == price` must panic
  `escrow: deposit must be a direct wallet call`. This proves
  `Deposit` requires `cur.Previous().IsUserCall()` — `IsUser()` alone
  is true for `MsgRun` too and would credit a deposit never paid.
  **This test must never be weakened, skipped, or "simplified".**
- `TestStrayCoinsDoNotChangeState` — `testing.IssueCoins(realmAddr, …)`
  with **no** function call: state unchanged, `totalPaid == 0`,
  `Deposit` still requires exactly `price`, a later `Release` still
  pays exactly `price` (stray dust stays).
- Extension: each new trust boundary gets its own adversarial test
  (e.g. a second realm calling in, a caller presenting someone else's
  origin, a replayed/duplicate call). The extension design must name
  its trust boundaries; QA writes one regression test per boundary.

### Layer 5 — gnodev E2E (the backstop — the ONLY place some properties are provable)

Unit tests **cannot execute payouts**: each crossing call runs under
its own message context whose banker holds only that call's
`OriginSend`, so a successful `Release`/`Refund` panics with a native
Go panic `revive` cannot catch (proven by 7 probes, 2026-12-09). The
following are therefore verified **only** on a live local chain:

- I4's balance half (seller/buyer balance `+price`, exactly, nobody
  else's) and I2's terminal transitions (release/refund actually
  executing, then a second call failing on-chain).
- `init` recording the deployer (`OriginCaller` is empty in unit
  tests — §5.0).
- Events (`chain.Emit`) — no unit-test API exists to assert them;
  verified via tx logs on gnodev.
- Filetest goldens (events + storage delta) — filetests are BLOCKED on
  v1.8.1, so there is no automated event assertion anywhere else.

E2E procedure (fresh `gnodev`, three keys, chain id `dev`):

1. `gnodev .` (Terminal A) — hot reload, gnoweb `:8888`.
2. `gnokey add buyer/seller/arbiter`; record `g1...` addresses.
3. `Initialize` → `Deposit` (exact `price`, `-send <price>ugnot`) →
   `Release` (buyer) — verify seller balance `+price` via
   `gnokey query bank/balances/<seller>` and via gnoweb Render.
4. Repeat on a fresh chain for the `Refund` path (arbiter) — buyer
   balance `+price`.
5. Negative E2E: second `Release`, `Release` after `Refund`,
   `Deposit` with wrong value, `Deposit` from a non-buyer — each must
   fail on-chain with state unchanged (check `State` via qeval after
   each).
6. Record the exact commands + outputs (no "works on my machine"
   without the log). GAS lines from the test harness are **never**
   quoted as call costs.

### Layer 6 — Frontend E2E (smoke)

- `npm run typecheck` + `npm run build` green (gate, §4).
- Against local `gnodev`: connect Adena (dev network), read escrow
  status, `Deposit` exact price, watch state flip to `Funded`.
  Frontend must display the realm state from qeval, never from local
  guesswork; amounts in BigInt ugnot only (1 GNOT = 1,000,000 ugnot).
- gnoweb Actions tab is the zero-frontend fallback: verify every
  crossing function is callable there before relying on the custom UI.

### Explicitly out of scope

Fork tests (no external integration — nothing to fork against; no
Gno mainnet-fork equivalent in the researched flow), Echidna/Medusa
(EVM tools), formal verification, gas-snapshot regression (record gas
from `gnokey` output as evidence only, no pass/fail threshold).

## 2. Invariant coverage matrix

Gate: **every invariant has ≥1 test that can fail if the invariant
breaks.** A test that cannot fail is not coverage.

### Core invariants (DESIGN §2.9, I1–I6)

| Invariant | Statement (short) | Covered by (green now) | Gap / backstop |
|---|---|---|---|
| **I1** balance conservation (stray-tolerant) | `totalPaid <= price`; `== price` iff terminal; realm balance `>= price` while `Funded` | `checkInvariants()` after every sequence step; `TestStrayCoinsDoNotChangeState` | Balance half (realm `>= price`, dust stays) NOT covered by a green unit test — gnodev E2E §1-Layer 5 only |
| **I2** terminal states absorbing | No state/funds move after `Released`/`Refunded`; `Release`/`Refund` each ≤ once, never both | Both enumerations (aborted calls move nothing; payout steps skipped) | Terminal transitions themselves NOT executable in unit tests — gnodev E2E only |
| **I3** access control | Each function succeeds only for its role(s); `Deposit` only via direct EOA call | `TestInitializeRejectsNonDeployer`, `TestDepositRejectsNonBuyer`, `TestReleaseRejectsSellerOrStranger`, `TestRefundRejectsBuyerOrSellerOrStranger`, `TestDepositRejectsMsgRunCaller`, both enumerations (4 callers × 3 functions) | `MsgRun` shape only for `Deposit` — extension must add equivalent tests for any new payment-accepting function |
| **I4** exact payout | Seller/buyer `+price` exactly, nobody else, no dust/fee/rounding | **NOT covered by any green test** (payout filetests BLOCKED; unit tests assert only the state half `totalPaid == price`) | gnodev E2E is the ONLY verification |
| **I5** state/funds consistency | Never owes `price` in `Created`; never pays after terminal; roles/price immutable after `Initialize` | `checkInvariants()` + `checkRolesAndPrice()` after every step; `TestInitializeRejectsTwice` (roles/price unchanged); `TestDepositRejectsBeforeInitialize` | — |
| **I6** payment-envelope integrity | `Deposit` credits only its own envelope; stray transfers never count; `Release`/`Refund`/`Initialize` accept zero coins | `TestDepositRejectsWrongValue`, `TestDepositRejectsWrongDenomOrMultiCoin`, `TestDepositAmountTable`, `TestRelease/RefundRejectsAttachedCoins`, `TestDepositRejectsMsgRunCaller`, `TestStrayCoinsDoNotChangeState` | `Initialize`-with-coins case: verify a rejection test exists in Phase 2 (add if missing) |

### Extension invariants — TBD (pending System Analyst design)

The coordinator has **not yet forwarded** the approved extension
design. When it arrives, QA will:

1. Extract every new invariant the design states (numbered I7+ in the
   design's own §2.9-style list — if the design states no invariants,
   that is a spec defect and goes back to the System Analyst before
   any test is written).
2. Extend the matrix above with one row per new invariant, naming the
   covering test(s) and the gap/backstop for each.
3. Add the new functions to the Layer-2 tables, the Layer-3
   enumeration alphabet, and the Layer-4 adversarial set.
4. Refuse a QA PASS while any extension invariant has no failing-capable
   test.

Known extension risks to watch for (from the reference design's cut
list — only if the extension touches them): multi-milestone /
multi-deal state (per-deal maps change the conservation statement),
any new payment-accepting function (needs its own B05 test), any
cross-realm call (re-entrancy class stops being structurally absent),
any arithmetic on money (rounding/overflow surface returns), any
`gno.land/p/...` import (breaks the hermetic-test discipline,
DESIGN §3.1).

## 3. Pre-testnet-deploy checklist (roles/qa.md §6.5 — the 8 steps)

All 8 must be checked before any testnet `addpkg`. QA owns steps 1–5
and 8 (verification); Backend owns 6–7 (execution). **QA does not
deploy.**

1. `gno fmt ./... && gno lint ./... && gno test ./...` (or
   `gno test -v .`) — **green, every time, before anything else.**
   Gate on "0 test errors" (filetest import caveat, header (f)).
2. Unit tests in `_test.gno`: happy path + every revert/abort path
   (`uassert.AbortsWithMessage` / `assertAborts` with exact strings),
   unauthorised caller per guarded function (user vs realm vs spoofed
   `cur`), zero/max amounts, duplicate calls, expired deadlines,
   paused state (where applicable).
3. State invariants as functions (`checkInvariants()`,
   `VerifyInvariant()`, …) and assert them after every step in
   lifecycle tests — conservation, solvency, supply == Σ balances
   (as applicable to the extension).
4. Filetest (`filetests/*_filetest.gno`) for the end-to-end flow:
   create → fund → act → settle, with `// SEND:` envelopes; run
   `gno test -run "_filetest.gno" .`. **CURRENTLY BLOCKED on v1.8.1**
   — filetests fail setup (init deployer `""`, `SetRealm` no-op in
   `main`; restoring them re-introduces the "1 build errors" RPC
   download failure). Step 4 is therefore **WAIVED with a recorded
   reason** until the toolchain unblocks it, and its coverage
   (events, storage delta, golden happy path) is carried by Layer 5
   gnodev E2E instead. Never "update goldens" to make a red test
   green.
5. Run the AI review guide's 11 checks by hand (or the
   ironclad/auditrules scanners): `IsCurrent()` on every crossing
   function that reads caller identity, `IsUserCall()` on every
   payment, no exported mutable pointers, no stored `realm`,
   `Render` sanitised, `GetCoin` not `GetCoins`.
6. Local chain: `gnodev .` — exercise every `gnokey maketx call`
   that will run on testnet, with real sends (Layer 5 above).
7. Testnet (Onyx, chain-id `onyx-1`, RPC
   `https://rpc.onyx.testnets.gno.land:443`): fund key at
   `faucet.gno.land`, set `gnomod.toml` module path to the deployer's
   own `g1…` namespace, `gno test -v .` once more, then
   `gnokey maketx addpkg -pkgpath gno.land/r/<g1>/… -pkgdir .
   -broadcast …`. Realms are immutable — a fix is a new path
   (`…/v2`), so **never deploy with a known-failing test**.
8. After `addpkg`, wait for GPAS approval, then smoke-test with real
   calls on the live realm and re-run the invariant checks against
   live state; crossing wrappers that unit tests *cannot* cover
   (`IsUserCall` paths) are verified here, not in `gno test`.

## 4. Release gate — QA PASS criteria

**QA PASS requires ALL of the following, with fresh evidence in the
report (command + output, not memory):**

1. `gno test -v .` — **all tests pass, 0 failures**, including the
   extension's new tests. No skipped tests, no commented-out tests,
   no `t.Skip`.
2. `gno fmt -diff .` clean and `gno lint .` clean.
3. Frontend `npm run typecheck` and `npm run build` green.
4. **Panic-string coverage:** every panic string in DESIGN §2.6
   (plus every new string the extension adds) has ≥1 test that
   triggers it — except the known dead string
   `"escrow: not initialized yet"`, which needs a DESIGN amendment
   (drop it, or emit it) and is recorded as such, not silently
   dropped from the gate.
5. **Invariant matrix (§2) complete:** every invariant I1–I6 and
   every extension invariant I7+ has ≥1 failing-capable test; every
   gap lists its backstop (gnodev E2E or testnet smoke) **and that
   backstop has actually been run** with its log attached.
6. **Layer 5 gnodev E2E run on a fresh chain** for both the `Release`
   and the `Refund` paths, with seller/buyer balance `+price`
   verified via `gnokey query bank/balances` and via gnoweb Render,
   plus the negative E2E cases (double-release, release-after-refund,
   wrong-value deposit, non-buyer deposit) all failing on-chain with
   state unchanged.
7. **No known-failing or known-untested money path.** In particular:
   I4's balance half verified on a live chain (not "assumed from
   `totalPaid`"), and the B05 regression test green and unmodified.
8. **Rename landed (D1):** realm path, `Render` title, README, and UI
   all say "Tavern Tab" — no "Tavern Escrow" remains in any
   user-visible surface. (Phase 1 note: the entry copy still says
   "Tavern Escrow" everywhere; the rename is Backend/Frontend work,
   pending at plan time. QA verifies it in Phase 2, does not do it.)
9. **No new `[VERIFY]` left OPEN** in the test header without a named
   owner and a decision date. New `[VERIFY]` items found during
   Phase 2 are either resolved with evidence or listed as explicit
   gate exceptions approved by the coordinator — never silently
   carried.
10. **No scope alarms:** zero `gno.land/p/...` imports in the realm
    (DESIGN §3.1) unless the System Analyst approved one in writing;
    no new admin/setter/upgrade path unless the design specifies it
    and its tests exist.

**QA FAIL if any one of the above is false.** A QA FAIL report names
the failing criterion, the exact evidence (command + output), and
whether the fix belongs to Backend (production code), the System
Analyst (spec/design), or Frontend — QA does not fix production code
itself.

## 5. Phase 2 — what QA needs before starting

- [ ] System Analyst's approved extension design (with numbered
      invariants I7+, new functions, new states, new panic strings,
      and its trust boundaries named).
- [ ] Backend's implementation, with `gno test -v .` already run by
      Backend (QA re-runs independently — never takes a log on trust).
- [ ] Coordinator confirmation of the "Tavern Tab" rename scope
      (realm path? module path? README/UI only?) so gate criterion 8
      is checkable.
- [ ] Decision on the dead panic string `"escrow: not initialized
      yet"` (drop from DESIGN §2.6, or emit it somewhere) — open
      since 2026-12-09, header (e).

## 6. Known toolchain limits (do not re-litigate in Phase 2)

- `gno test`: no `-cover`, no fuzz. Substitute: table-driven edge
  values + exhaustive enumeration (Layers 2–3).
- Filetests BLOCKED on v1.8.1. Substitute: gnodev E2E (Layer 5).
- Unit tests cannot execute payouts (per-message banker). Backstop:
  gnodev E2E + testnet smoke (checklist steps 6–8).
- `gno test` runs with a fixed block time (2009-02-13T23:31:30Z);
  move it via `GetContext`/`SetContext` or `SkipHeights` (5 s/block)
  if the extension adds deadlines.
- One VM shared across a package's test functions: state persists
  between tests — unique addresses per test, delta assertions,
  `resetState()` first in every test.
- Never quote test-harness GAS lines as call costs.
- `GNOROOT` quirk: the installed binary bakes
  `GNOROOT="/__w/gno/gno"` (does not exist); export
  `GNOROOT="$HOME/.gno/src"` before every `gno` invocation.

---

## Phase 2 addendum — v2 "Tavern Board" (2026-12-09, DESIGN v2)

**Status: TDD RED (by design) — QA verdict PENDING, not PASS.** The v2
test suite is written (see below); the v2 realm does not exist yet —
`taverntab.gno` is still the v1-shaped realm from the mechanical rename
(`Initialize()` + globals, single deal). `gno test` fails with exactly
the expected errors: undefined v2 identifiers (`CreateEscrow`,
`DealCount`, `NextID`, `OpenCount`, `DealBuyer/…`, `deals`, `dealIDs`,
`nextID`, `openCount`, `Deal`) and the `Deposit` arity mismatch. The
test file itself is syntax-valid (`gno fmt -diff` clean). Nothing is
green until Backend implements the v2 realm to DESIGN §2; nothing ships
without a fresh QA PASS after that.

### V2 suite — `taverntab_test.gno` (2,077 lines, 49 test functions)

Fresh v2 suite written from DESIGN v2 §5 — the v1 suite is superseded,
not patched (preserved in the reference build). Contents:

- §5.1 #1–#17: CreateEscrow (9) + Deposit per deal (8), incl. B05
  regression #16 and cross-deal amount-confusion #17.
- §5.1 #20–#29: Release/Refund abort paths only (6 + 6, with #22/#27
  split into separate guard tests).
- §5.1 #31–#40: getters/listing/Render (10), incl. #33/#34/#35/#37/#39.
- EXTRA (3): creation isolation, getter isolation, Render weird paths.
- §5.2 tables (3): Deposit amounts per deal, Create prices, title lengths.
- §5.3 sequences (4): two-call (144), **cross-deal two-call (900
  pairs)**, three-call (1,728), stray coins.

### V2 invariant matrix (I1–I12 → covering tests)

| Invariant | Covered by (unit, green-able) | Gap / backstop |
|---|---|---|
| I1 per-deal conservation | `checkDealInvariants()` after every sequence step; `TestDepositMovesToFunded` (state half) | Balance half (realm `>= price` while Funded) — E2E only |
| I2 terminal absorbing | Guard tests #22/#27 (forceTerminal); enumerations (aborted calls move nothing; payout steps skipped) | Terminal TRANSITIONS — E2E only |
| I3 access control per deal | #3–#8, #11, #20, #26, #16 (B05), #40, both enumerations | — |
| I4 exact payout per deal | **No green unit test** (D-QA1) | gnodev E2E + testnet smoke ONLY |
| I5 state/funds consistency | `checkDealInvariants()` + `checkDealImmutable()` + `checkAggregate()` after every step | — |
| I6 envelope integrity | #4, #12, #13, #23, #28, #16, table tests, stray test | — |
| I7 ID allocation | #1, #2, #31, #32 | — |
| I8 aggregate conservation | `checkAggregate()` after every step; stray test (aggregate form) | Live-balance half — E2E only |
| I9 per-deal isolation | #17, EXTRA creation/getter isolation, `TestCrossDealTwoSequences` (900 pairs, I9 oracle per step) | Money half (#30) — E2E only |
| I10 open-set consistency | #33, #34, #35, #36, #37 (executable prefix), `checkAggregate()` (OpenCount vs manual count) | Release/refund decrement half — E2E only |
| I11 creation integrity | #1–#9, `TestCreatePriceTable`, `TestTitleLengthTable` | — |
| I12 bounded discovery | #35, #36, #38, #39, EXTRA weird-paths Render test | MAX_SCAN=500 window is a cost bound — Data Analyst gas measurements, not a unit test |

### Design deviations (recorded in the test file header, D-QA1–D-QA5)

- **D-QA1:** §5.1 #18/#19/#25/#30 (payout-success tests) OMITTED as
  unit tests — a successful Release/Refund cannot execute in `gno
  test` (per-message banker, v1-proven by 7 probes). Balance half
  (I4) + terminal transitions (I2) + #30 money isolation are E2E-only.
- **D-QA2:** #22/#27 implemented as GUARD tests via direct store
  write (`forceTerminal`); the transition is E2E-only.
- **D-QA3:** #33 uses `forceTerminal` for deal #1 (listing logic reads
  deal states; the transition is E2E-only).
- **D-QA4:** #37 implemented for its executable prefix only
  (create/deposit halves); decrement half is E2E-only.
- **D-QA5:** cross-deal enumeration prunes callers to {buyerA,
  buyerB, arbiterA, arbiterB, stranger} (sellers ≡ stranger for all
  money functions) — 30 atoms, 900 pairs.

### [VERIFY] resolutions by QA (recorded in the test file header)

- **(h) Store [VERIFY] RESOLVED — primary FAILS, use the fallback.**
  No `avl` package exists in the v1.8.1 stdlib; the only AVL is
  `gno.land/p/nt/avl/v0`, which DESIGN §3.1 forbids. Backend MUST
  implement `map[int64]Deal` + append-only `[]int64`. The test suite
  assumes store vars `deals` / `dealIDs` / `nextID` / `openCount` /
  `deployer` — Backend must use those exact internal names (or update
  `resetState`/`checkAggregate`). Backend/System Analyst still need to
  record this as a DESIGN amendment (§8.8/§11) — QA reports it, QA
  does not edit DESIGN.md.
- **(i) nextID ambiguity OPEN:** §2.4/§2.2 say the var "starts 0" but
  §2.5 + §5.1 #1 + I7 require it to start at 1. Tests assume 1 and
  assert only getter behaviour. Needs a one-line DESIGN amendment.
- **(j) `gno test` flags RESOLVED:** no `-cover`, no fuzz
  (`--help` confirms). Coverage gate = panic-string + function matrix.
- **(k) Title length bytes-vs-chars:** suite tests ASCII boundaries
  only; design should say "bytes" or the realm should count runes.

### What remains before QA PASS (Phase 2, in order)

1. Backend implements the v2 realm to DESIGN §2 (fallback store,
   `nextID` starting at 1) + records the store amendment in DESIGN.md.
2. QA re-runs `gno test -v .` independently — expect 49/49 PASS,
   0 FAIL — plus `gno fmt` / `gno lint` clean, frontend `typecheck` +
   `build` green, and the §5.4 grep gate (no retired `escrow: `
   strings in `taverntab.gno`).
3. QA runs the acceptance §8.3 break-the-realm check: flip the
   `IsUserCall` check → test #16 goes red; swap `price[id]` for
   `price[1]` in `Deposit` → test #17 goes red; restore and re-run
   green. (Requires the implemented realm; cannot run during TDD red.)
4. gnodev E2E (§5.4) with Backend: fresh devnet, `CreateEscrow` →
   `Deposit(1)` → `Release(1)` with seller balance `+price` verified,
   second tab created, refund path on a second deal, negative E2E
   cases — this is the ONLY verification for I4's balance half, I2's
   terminal transitions, I9's money half (#30), I10's decrement half,
   events, and `init`'s deployer-recording.
5. Frontend board checks (acceptance §8.5–§8.6) after the Frontend
   Phase 2 dispatch — not QA's run, but QA PASS requires their evidence.
6. Rename check (D1): realm path, `Render` title, README, UI all say
   "Tavern Tab" — no "Tavern Escrow" in any user-visible surface.
   (Note: the entry still contains "Tavern Escrow" in `DESIGN.md`'s
   history sections and the v1 references — those are historical, not
   user-visible; the gate covers the shipped surfaces.)
