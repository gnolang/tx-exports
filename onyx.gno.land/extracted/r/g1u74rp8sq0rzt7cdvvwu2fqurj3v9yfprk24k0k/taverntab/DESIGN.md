# Tavern Tab — System Design (v2, hackathon entry)

> **Role:** System Analyst design doc. Backend builds the realm from §2–§4, QA
> writes tests first (TDD) from §5, Frontend builds the dApp from §6. Nobody
> builds anything not in this doc without the PM's sign-off.
>
> **Status:** design v2 — 2026-12-09. **Hackathon entry build.** This doc
> supersedes the reference design v1 (`DESIGN.md` v1, "Tavern Escrow",
> validated 28/28 `gno test` PASS) and turns it into the shippable entry.
> The validated core is kept intact: the per-deal state machine, invariants
> I1–I6 (now per deal), the envelope/state/role check order, and the
> Gno-native money rules (§2.7). What changes is the shape around it:
> one realm now holds **many** escrows, discoverable on a board.
>
> **Entry name: "Tavern Tab"** (coordinator decision D1, 9 Dec 2026 07:53 WIB).
> A live Onyx realm named TavernEscrow already exists — shipping under the
> same name risks a creativity hit and judge confusion. "Tavern Tab" has no
> "Gno" prefix (hackathon rule), is distinct from TavernEscrow /
> TavernLedger / TavernOdds / GnoTab, and fits the semantics: a patron opens
> a tab, the tab is settled at the end. Package name `taverntab`.
> Realm path, local: `gno.land/r/dev/taverntab`; testnet (when gated):
> `gno.land/r/<deployer-g1-address>/taverntab`.
>
> **Do NOT submit to DoraHacks, register, or create the public repo from
> this doc.** Testnet deploy is PM-gated (§4.4). No mainnet, no money spent,
> no external contact.
>
> **Stack:** Gno (interpreted Go) on Gno.land — `gno` toolchain v1.8.1
> pinned (`GNOROOT=$HOME/.gno/src`, see TOOLCHAIN.md) + `gnokey` +
> `gnodev` local devnet; TypeScript + `@gnolang/gno-js-client` 4.1.0 +
> `@adena-wallet/sdk` 0.1.3 + Adena wallet for the dApp (versions verified
> in the reference build; Frontend re-confirms at build time).
>
> **Sources:** `~/workspace/bounty-hunters/web3-knowledge/` — `security.md`,
> `testing.md`, `dapp-frontend.md`, `hackathon-playbook.md`,
> `roles/system-analyst.md` (§G: Gno threat model, G2/G3). Gno mechanics
> from `docs.gno.land` (Getting started, Realms, Testing, Effective Gno,
> Interrealm v2) and live Onyx realms. Uncertain claims are marked
> `[VERIFY]`, not stated as fact.

---

## 0. Context — the target, in one paragraph

Gnome Tavern Hackathon on Gno.land (DoraHacks, 23 Nov–18 Dec 2026;
submissions close 18 Dec 2026 01:00 UTC = **08:00 WIB**; $40k pool in
GNOT — $10k upfront [1st $2,000, 2nd $1,000, 14 × $500 Builder Awards]
plus retention prizes; secondary sources disagree on the retention split,
$30k vs $10k — PM verifies against the DoraHacks page at submission
time). Judging: technical 40%, user appeal 20%, creativity 20%, docs +
demo 20%. Submission needs a live testnet deploy + public repo + README +
**mandatory demo video**; project name must NOT use a "Gno" prefix.
Gno.land is a Layer 1 whose smart contracts ("realms") are written in
Gno, a deterministic variant of Go: no goroutines, no `os`, no networking,
only stdlib or `gno.land/...` imports. A realm (`gno.land/r/...`) is a
stateful smart contract; a pure package (`gno.land/p/...`) is a stateless
library that cannot import realms. Top-level (global) variables in a realm
are automatically persisted after each transaction — there is no storage
API to learn. Realms are immutable once deployed: a new version is a new
path.

---

## 1. The extension — one realm, many tabs: the Tavern Board

### 1.1 Decision

**Extension: a multi-escrow registry — the Tavern Board.** One realm
holds many independent escrows ("tabs"). Anyone with a wallet can pin a
new tab to the board (`CreateEscrow`), anyone can browse the open tabs
(`ListOpenIDs` + per-deal getters, rendered by `Render` as the board),
and each tab runs the validated v1 state machine on its own
(buyer deposits → buyer/arbiter releases → seller is paid, or arbiter
refunds). The v1 realm was one deal per deployment; the v2 realm is a
product: a judge opens the board, sees real open tabs, creates one, funds
it, and settles it — no deploy, no setup, no instructions.

The tavern framing is the creative angle, and it is load-bearing, not
decoration: a tab is exactly what an escrow is — credit extended on trust
until settlement — and the arbiter is the innkeeper who settles a
disputed tab. User-facing copy calls a deal a "tab"; the code keeps the
validated `Deposit` / `Release` / `Refund` names so the v1 test and
security reasoning still map 1:1.

### 1.2 Why this extension (judging-weighted)

| Criterion (weight) | How the Board scores |
|---|---|
| **Technical 40%** | The hard part is named in §1.3: per-deal invariant isolation + bounded discovery in a shared realm. Every v1 invariant must now hold **per deal, independently**, plus an aggregate conservation law over the shared bank balance, plus enumeration that cannot be DoS'd by board size. That is a real distributed-accounting problem in ~150 extra lines, not a CRUD wrapper. |
| **Appeal 20%** | A judge can use it with zero instructions: open the board, see open tabs with titles and prices, create one in one form, fund it in one click. No deploy-your-own-realm step (v1's fatal usability flaw as a product), no setup. The gnoweb board works with no custom frontend at all. |
| **Creativity 20%** | Escrow-as-a-tavern-tab is a fresh angle on a known primitive; the board turns a single-deal contract into a place. Distinct name (D1) avoids the existing TavernEscrow collision. |
| **Docs + demo 20%** | One demo flow (create → fund → settle, §6.4) with a visible on-chain state change at each step; the board itself is the demo backdrop. |

### 1.3 The hardest technical part (name it)

**Per-deal invariant isolation in a shared realm with bounded discovery.**
Concretely: the realm's single bank balance now co-mingles the funds of
many independent deals plus stray dust, and the board must list open
deals without unbounded iteration. The design must prove three things at
once, and each has a different failure mode:

1. **No cross-deal leakage (I9).** A call naming deal `j` must mutate
   only deal `j` — its state, its `totalPaid`, its payout. The #1 new
   bug class is a role/price/state read that accidentally uses the
   wrong deal (or a leftover global from v1). Every role check, every
   price read, every payout in §2.5 reads its values from deal `id` in
   the same call — there are no role/price globals left to read by
   mistake (§2.4 deletes them).
2. **Aggregate conservation (I8).** The realm never owes more than it
   holds: `balance ≥ Σ price over Funded deals`, and total ever paid
   out `= Σ totalPaid = Σ price over terminal deals`. One deal's
   deposit must never fund another deal's release. The payout path
   sends exactly `price[id]` to the payee of deal `id`, once, from a
   terminal flip that happens first (CEI per deal).
3. **Bounded discovery (I12).** `ListOpenIDs` and `Render` must cost
   O(page), not O(board). A board with 10,000 closed tabs must not make
   a read expensive or a render time out. Both are capped by constants
   (`MAX_SCAN = 500` examined deals per list call, `limit ≤ 50`,
   Render shows at most the 20 newest open tabs).

If any of the three fails, the entry is either unsafe (1, 2) or
unusable at scale (3). QA's cross-deal tests (§5.3) exist to break
exactly these three.

### 1.4 Candidates considered and rejected

| Candidate | Verdict | Why (one line each) |
|---|---|---|
| **Multi-escrow registry / board (CHOSEN)** | **Build** | Fixes v1's product flaw (one deploy per deal), hardest part is real accounting, demo is one flow. |
| Milestone-based release (split payment across milestones) | Cut | Real, but it adds arithmetic (bps splits, dust) to the payout path — the one place v1 deliberately has none — and a live testnet MilestoneEscrow already explores it. Longer demo (N releases), weaker novelty. V2 direction after the board, not instead of it. |
| Dispute voting / arbiter reputation | Cut | Governance/economic failure modes (Sybil, vote buying, cold start with zero history) that cannot be demoed honestly in 3 minutes and cannot be tested to a verdict in 9 days. Reputation with no history is theatre. |
| Escrow templates | Cut | Thin: a template is a preset, not a mechanism. Scores near zero on technical 40%. |
| Tavern-themed marketplace flow (listings + chat + profiles) | Cut | Scope creep by definition: profiles, messaging, and search are three more products. The board IS the marketplace's settlement layer; the rest is off-chain UI, not on-chain value. |
| GRC20 token escrow | Cut (as v1) | Decimals normalisation + `approve`/`transferFrom` + a third-party package dependency; no arbiter/dispute learning per line. Separate build, not a flag. |

### 1.5 What v2 keeps from v1 (unchanged, by design)

- The per-deal state machine: `Created → Funded → Released | Refunded`,
  terminal states absorbing (§2.3). Numeric values 1–4 identical to v1.
- Invariants I1–I6, restated per deal (§2.9).
- The check order, generalised: **envelope guards → existence → state →
  role → amount** (§2.5). (v1's lesson, §5.1 #12: state before role.)
- The Gno money rules (§2.7): exact-envelope deposit, `IsUserCall()`
  payment guard (B05), caller identity from `cur.Previous()`, Banker
  payouts with no recipient code, panic rolls back everything,
  stray-transfer tolerance.
- CEI ordering on payouts; no arithmetic on money (assignment only);
  no oracle, no signature, no reentrancy guard (structurally absent).
- No admin, no setters, no upgrade path — the board has no owner powers
  at all (§2.1).

### 1.6 What v2 deliberately removes (breaking changes from v1 — read first)

| v1 element | v2 fate | Reason |
|---|---|---|
| `Initialize()` + realm-level `Uninitialized` state | **Removed.** No `Initialize`, no realm-level `state` var. | The board is open: anyone creates a deal at any time. A one-time deployer-gated setup step would make the board unusable until the deployer acts, and would let the deployer be a gatekeeper. Deploy = `addpkg` only; the board is live immediately. |
| Realm-level globals `buyer/seller/arbiter/price/state/totalPaid` | **Removed.** All live inside the `Deal` struct (§2.4). | Globals are the cross-deal leakage vector (§1.3.1). There must be nothing for a function to read except deal `id`. |
| `deployer` powers | **Removed.** `deployer` is still recorded in `init` and shown in `Render` (provenance: who pinned up the board), but grants no powers. | No admin = no admin attack surface and no gatekeeper. The arbiter *of each deal* is that deal's emergency mechanism. |
| Panic prefix `escrow: ` | **Changed to `tavern: `** (all messages, §2.6). | Matches the entry name; avoids confusion with the existing on-chain TavernEscrow realm. Cost is low: QA rewrites the panic assertions anyway (every function gains an `id` parameter). |
| `State() / StateName() / Price() / Buyer() / Seller() / Arbiter() / TotalPaid()` (global getters) | **Replaced** by per-deal getters (§2.5). | Same reason as the globals. The v1 getter names do not exist in v2; Frontend must not call them. |
| `Render` ignores `path` | **Changed:** `Render` routes on `path` (§2.6). | Board home vs deal detail. |
| `Deposit()` / `Release()` / `Refund()` with no arguments | **Gain an `id int64` parameter.** | They must name their deal. |

---

## 2. Full spec — the `taverntab` realm

### 2.1 Roles (per deal, set at creation — there is no realm-level role)

| Role | Who | Powers (per deal `id`) |
|---|---|---|
| `deployer` (board keeper) | address that deployed the realm (recorded in `init`) | **None.** Recorded for provenance and shown in `Render` only. Cannot create, fund, settle, pause, or sweep anything. |
| `buyer` | address that called `CreateEscrow` for deal `id` (caller = buyer, enforced) | `Deposit(id)` only, on deal `id` |
| `seller` | address passed to `CreateEscrow` | none on-chain (receives ugnot on `Release(id)`) |
| `arbiter` | address passed to `CreateEscrow` | `Release(id)` and `Refund(id)` (dispute resolution for deal `id`) |

- All three deal roles are stored inside the `Deal` struct and are
  **immutable after `CreateEscrow`** — there is no setter, no admin, no
  upgrade path. (Realms are immutable by platform design anyway: a new
  version is a new path.)
- `CreateEscrow` **must** reject: any zero/invalid seller or arbiter
  address, any two of buyer/seller/arbiter being the same address, a
  non-positive price, and an invalid title (§2.5). A buyer who is also
  the seller could release to themselves; an arbiter who is also a party
  is not an arbiter. The deployer MAY coincide with a deal role (e.g.
  the deployer opens the first demo tab as buyer) — that is not a
  duplicate-role violation, only role-vs-role duplication within one
  deal is.
- The price is set at `CreateEscrow` and is immutable per deal: `price
  int64` (in **ugnot**; 1 GNOT = 1,000,000 ugnot). One deal = one
  fixed-price tab. This keeps partial deposits, overpayment handling,
  and change-making out of the design entirely, per deal.

### 2.2 Why there is no `Initialize` step (the structural change from v1)

v1 needed `Initialize` because a Gno `init` takes no caller arguments
and a single-deal realm had to receive its roles from somewhere. v2
has no single deal to initialise: the roles are supplied per deal, at
creation, by the buyer. So the `init`-plus-`Initialize` pattern
collapses to just `init`:

```
addpkg --> board live immediately. No setup transaction, no gatekeeper.
CreateEscrow --> deal Created --> Deposit --> Funded --> Release/Refund.
```

- `init(cur realm)` records `deployer =
  unsafe.OriginCaller()`, starts the ID allocator at `nextID = 1`,
  and creates the `deals` map (amendments A12/A13). A fresh board is
  visibly empty: `DealCount() == 0`, `NextID() == 1` (§2.9 I7).
- **Rejected alternative:** keep a deployer-gated `Initialize` that
  sets a board fee / allowlist / admin. It reintroduces a gatekeeper
  and an admin key for a 9-day entry whose trust model is "the code is
  the deal". Cut; see §7 (creation fee / spam prevention is future work,
  not an admin).

### 2.3 State machine (per deal)

```
              CreateEscrow()         Deposit(id)              Release(id)
   (no deal) ───────────────► ┌─────────┐  (buyer,     ┌────────┐  (buyer or  ┌──────────┐
                              │ Created │ ───────────► │ Funded │ ───────────► │ Released │
                              └─────────┘  send==price└────────┘  arbiter)    └──────────┘
                                                        │                    (terminal)
                                                        │ Refund(id)
                                                        │ (arbiter only)
                                                        ▼
                                                  ┌──────────┐
                                                  │ Refunded │
                                                  └──────────┘
                                                   (terminal)
```

- **Deal states:** `const (Created = 1; Funded = 2; Released = 3;
  Refunded = 4)` — explicit integers, not `iota`, identical numeric
  values to v1 so the frontend's state mapping survives. There is no
  `Uninitialized` (0) in v2: a deal either exists (state 1–4) or it
  does not (`DealExists(id) == false`). `StateName` returns `"Unknown"`
  for any value outside 1–4 (defensive; unreachable through the API).
- **Allowed transitions (and only these, per deal):**
  - `(none) → Created` via `CreateEscrow()` (assigns the next ID).
  - `Created → Funded` via `Deposit(id)`.
  - `Funded → Released` via `Release(id)`.
  - `Funded → Refunded` via `Refund(id)`.
- **Terminal states are absorbing, per deal:** `Released` and `Refunded`
  have no outgoing transitions. No function may move funds or change
  state for a deal in a terminal state. This is the property that makes
  double-release impossible by construction, not just by a guard — now
  per deal, independently (I2, I9).
- **No dispute state.** A dispute is not a state — it is the off-chain
  situation in which the arbiter is asked to call `Release(id)` or
  `Refund(id)` instead of the buyer calling `Release(id)`. Cut (see §7).
- **No expiry/timeout state.** Cut (see §7): funds can still sit in
  `Funded` forever if the buyer disappears and the arbiter never acts.
  That is v1's known limitation, carried over honestly and visibly
  (the board shows the stuck tab; the arbiter can always refund).

### 2.4 State (what is stored — package-level vars, auto-persisted)

| Var | Type | Meaning |
|---|---|---|
| `deployer` | `address` | recorded in `init`; no powers (§2.1) |
| `nextID` | `int64` | next deal ID to assign; starts 1 (amendment A12), first deal gets ID 1. `DealCount() == nextID - 1`. Never decreases, never reused. |
| `deals` | ordered store of `Deal`, keyed by ID (§3.1: `map[int64]Deal` + append-only `[]int64` fallback — amendment A11; the `avl.Tree` primary failed its [VERIFY]) | the board itself |
| `openCount` | `int64` | number of deals currently in `Created` or `Funded` state. Maintained incrementally (see below); `ListOpenIDs` and `Render` must agree with it (I10). |

```go
// Deal is one tab on the board. All money/state fields live here —
// there are no per-deal globals anywhere else in the realm.
type Deal struct {
    ID        int64
    Buyer     address
    Seller    address
    Arbiter   address
    Price     int64  // ugnot; > 0, immutable
    State     int    // 1–4, §2.3
    TotalPaid int64  // ugnot ever paid out for this deal; 0 until a payout, then exactly Price
    Title     string // 1–80 bytes (amendment A14), no newline/CR; shown on the board and in Render
}
```

- `openCount` maintenance (Backend must implement exactly this, so I10
  is checkable): `CreateEscrow` increments it (new deal is `Created`,
  hence open); `Release`/`Refund` decrement it (deal leaves the open
  set); `Deposit` does not change it (`Created → Funded` stays open).
  No other function touches it. If Backend's store can count the open
  set by iteration instead, that is acceptable ONLY if the iteration is
  bounded the same way as `ListOpenIDs` (§2.5) — otherwise keep the
  counter. Either way the invariant is the same: `OpenCount()` equals
  the number of deals in `Created` or `Funded`.
- No slices of deals are stored as a separate list in the primary
  design (the `avl.Tree` is the ordered store); the fallback design
  keeps an append-only `[]int64` of IDs in creation order (§3.1).
- The realm's ugnot balance is NOT stored as a var. It lives in the
  bank module and is read from there by realm address, as in v1.


### 2.5 Functions

**Check order (normative, all crossing functions).** The v1 lesson
(state-before-role, DESIGN v1 §5.1 #12 — the fix that unblocked the
28/28 gate) generalises to: **envelope guards → existence → state →
role → amount.** Concretely:

1. Envelope guards first (they need no deal): `IsUserCall()` for
   payment-adjacent calls; reject attached coins on non-payable calls.
2. Existence: the deal must exist (`1 ≤ id < nextID`), else panic
   `tavern: unknown deal`. (State cannot be read before this.)
3. State: the deal must be in the required state, else panic
   `tavern: invalid state (want <X>, have <Y>)` with state names.
4. Role: the caller must be the deal's role, else the role panic.
5. Amount (Deposit only): the envelope must be exactly `price[id]`.

A function that checks in a different order is wrong even if it
rejects the same calls — the panic message is part of the contract
(§2.6) and QA matches on it.

**Crossing functions** (first parameter `cur realm`; called via
`gnokey maketx call`, gnoweb Actions tab, or Adena — the chain routes
them as `MsgCall`):

| Function | Signature | Caller | State required | Effect |
|---|---|---|---|---|
| `init` | `func init(cur realm)` | chain, at `addpkg` | — | Records `deployer = unsafe.OriginCaller()`; nothing else |
| `CreateEscrow` | `func CreateEscrow(cur realm, seller, arbiter address, price int64, title string) int64` | any direct EOA call; caller becomes `buyer` | — (board always live) | Validates (no attached coins; direct wallet call; seller/arbiter valid; roles pairwise distinct incl. caller; `price > 0`; title 1–80 bytes (amendment A14), no `\n`/`\r`); assigns `id = nextID` then `nextID++` (first deal: id 1); stores the deal in `Created` with `totalPaid = 0`; `openCount++`; emits `EscrowCreated`; **returns the new id** |
| `Deposit` | `func Deposit(cur realm, id int64)` | `buyer` of deal `id` only, direct EOA call | deal `Created` | Requires the attached send envelope to be exactly `price[id]` ugnot (§2.7); deal → `Funded`; `totalPaid` unchanged; `openCount` unchanged; emits `Deposited` |
| `Release` | `func Release(cur realm, id int64)` | `buyer` **or** `arbiter` of deal `id` | deal `Funded` | Rejects any attached coins; deal → `Released` **first**, `totalPaid = price[id]`, `openCount--`, then sends `price[id]` ugnot to `seller[id]` via the Banker; emits `Released` |
| `Refund` | `func Refund(cur realm, id int64)` | `arbiter` of deal `id` only | deal `Funded` | Rejects any attached coins; deal → `Refunded` **first**, `totalPaid = price[id]`, `openCount--`, then sends `price[id]` ugnot to `buyer[id]` via the Banker; emits `Refunded` |

**Plain read functions** (no `realm` parameter; callable via
`gnokey query vm/qeval` / gno-js-client evaluate with no wallet, no
transaction). Single-value returns only — the v1 [VERIFY] on qeval
multi-value decoding was never resolved in favour of tuples, so the
contract stays with one value per getter, exactly as v1:

| Function | Signature | Returns |
|---|---|---|
| `DealCount` | `func DealCount() int64` | number of deals ever created (`0` on a fresh board; `== nextID - 1` when `nextID > 0`) |
| `NextID` | `func NextID() int64` | next ID to be assigned (`1` on a fresh board) |
| `OpenCount` | `func OpenCount() int64` | number of deals in `Created` or `Funded` |
| `DealExists` | `func DealExists(id int64) bool` | `true` iff `1 ≤ id < nextID` |
| `DealBuyer` / `DealSeller` / `DealArbiter` | `func DealBuyer(id int64) address` (etc.) | the deal's role address; panics `tavern: unknown deal` if the deal does not exist |
| `DealPrice` | `func DealPrice(id int64) int64` | price in ugnot; panics `tavern: unknown deal` if absent |
| `DealState` | `func DealState(id int64) int` | `1–4` per §2.3; panics `tavern: unknown deal` if absent |
| `DealStateName` | `func DealStateName(id int64) string` | `"Created"` / `"Funded"` / `"Released"` / `"Refunded"`; panics `tavern: unknown deal` if absent |
| `DealTotalPaid` | `func DealTotalPaid(id int64) int64` | ugnot ever paid out for this deal; panics `tavern: unknown deal` if absent |
| `DealTitle` | `func DealTitle(id int64) string` | the deal's title; panics `tavern: unknown deal` if absent |
| `Deployer` | `func Deployer() address` | the board keeper (no powers) |
| `ListOpenIDs` | `func ListOpenIDs(offset, limit int64) string` | comma-separated decimal deal IDs, **newest first** (highest ID first), containing only deals in `Created` or `Funded`, at most `limit` IDs, skipping the first `offset` matches. `""` when there is nothing to return. See bounds below. |
| `Render` | `func Render(path string) string` | Markdown for gnoweb (§2.6) |

**`ListOpenIDs` bounds (normative).** `limit < 1 || limit > 50` →
panic `tavern: invalid limit`. `offset < 0` → panic
`tavern: invalid offset`. `offset` beyond the last open deal → `""`
(not a panic). Implementation examines at most `MAX_SCAN = 500` deals
per call, scanning IDs downward from `nextID - 1`: if the page is not
filled within the scan window, it returns the matches found so far
(possibly fewer than `limit`, possibly `""`). This is the DoS bound
(I12): the cost of a list call is O(500) worst-case, independent of
board size. For the demo (tens of deals) the window never binds; the
bound is the defence, not the behaviour.

Notes for Backend:

- `CreateEscrow` requires a **direct wallet call** (`IsUserCall()`),
  like `Deposit`. Rationale: the buyer of a deal must be an EOA,
  because `Deposit` requires an EOA — a deal whose buyer is a code
  realm could never be funded and would sit on the board as junk
  forever. One uniform rule ("every buyer is a direct wallet caller")
  is cheaper than a stranded-deal cleanup. The panic is
  `tavern: must be a direct wallet call` (distinct from Deposit's
  message, §2.6). Considered and rejected: allowing realm buyers for
  future composability — out of scope for a 9-day entry; see §7.
- `CreateEscrow` **returns the new id.** The return value is for
  `gnokey` / filetest convenience. The Frontend MUST NOT depend on
  the wallet SDK surfacing a `MsgCall` return value: after a confirmed
  `CreateEscrow`, it derives the new id as `NextID() - 1` re-read from
  the chain (§6). If Backend/QA confirm the SDK does surface the
  return value, Frontend may use it as a fast path — but the
  `NextID() - 1` read is the contract, not the fallback. (Race note:
  two buyers creating concurrently get adjacent IDs; each frontend
  re-reads `NextID()` after its own receipt, so each sees its own id
  as long as it reads promptly — and the created deal is also
  identifiable by (buyer, seller, price, title) if the read ever
  disagrees. Documented, not solved: no locking is possible or wanted
  on a sequential ID allocator.)
- `Deposit(id)` takes **no amount parameter**. The amount arrives as
  the transaction's send envelope (`-send <amount>ugnot` on
  `gnokey maketx call`; the `send` field on an Adena/gnoweb call).
  Reading it is `unsafe.OriginSend()` — see §2.7.
- `Release(id)` / `Refund(id)` take only the id. The amount is always
  exactly `price[id]`.
- There is **no function that accepts stray coins**: `CreateEscrow` /
  `Release` / `Refund` panic if `len(unsafe.OriginSend()) != 0`.
  `Deposit` is the only function that accepts coins, and only the exact
  amount for its deal.
- The realm's ugnot balance is NOT exposed by a realm function. It is
  read from the bank module by realm address
  (`gnokey query bank/balances/<realm-g1-address>`, or the gnoweb page)
  — the canonical chain-level read. The realm address is derived from
  the package path; Backend records it in the README after the first
  local deploy.
- Getters panic (do not return zero values) on an unknown deal id.
  Rationale: a zero `price` / empty buyer for a nonexistent deal is
  indistinguishable from a real deal's data in the UI; loud failure
  beats a silent wrong render. Frontend checks `DealExists(id)` before
  reading a deal it did not just list.
- **ID 0 is never a deal.** `DealExists(0) == false`, all getters and
  all crossing functions panic `tavern: unknown deal` on id 0 (and on
  any negative id, and any id `≥ nextID`).

### 2.6 Events and Render output (gnoweb)

**Events** — Gno has no Solidity-style typed events. The equivalent is
`chain.Emit(eventName, key, value, ...)` with string attributes
(verified in v1 at toolchain v1.8.1: `chain.Emit` takes
`(typ string, attrs ...string)` with an even number of attribute
strings as alternating key/value pairs). Backend must emit exactly
these, with these attribute keys:

```
EscrowCreated: id=<id>, buyer=<addr>, seller=<addr>, arbiter=<addr>, price=<ugnot>, title=<title>
Deposited:     id=<id>, buyer=<addr>, amount=<ugnot>
Released:      id=<id>, seller=<addr>, amount=<ugnot>
Refunded:      id=<id>, buyer=<addr>, amount=<ugnot>
```

Amounts are raw ugnot integers as decimal strings; addresses are
`g1...` strings; `id` is a decimal integer. Events are the only cheap
off-chain record of what happened — the frontend and any indexer read
these, not the state vars. (Note: the title travels in the
`EscrowCreated` event as a raw string; event consumers must not split
on commas inside it. The frontend does not parse events for state —
it re-reads via qeval, §6.)

**Render** — `Render(path string) string` returns Markdown that gnoweb
renders as the realm's page. It must show, at minimum: project title
("Tavern Tab"), the board keeper (`deployer`), `DealCount()` and
`OpenCount()`, the open deals (newest first, at most the **20** newest
open — the Render bound, same rationale as I12), each with id, title,
price in GNOT (ugnot / 1,000,000, integer GNOT plus remainder ugnot —
display only, integer division, no funds effect), state name, and the
three role addresses; and a one-line "how to use" (create a tab →
deposit the exact price → release to the seller or refund to the
buyer, via gnoweb Actions or `gnokey`). Routes: `path == ""` → the
board home; `path == "deal/<id>"` (decimal id, e.g. `deal/3`) → the
deal detail view (same fields, one deal, plus `totalPaid`); any other
path → the board home. Render is read-only and **must never panic on
any input**: unknown deal ids in the path render as "no such tab",
empty board renders as an empty board, any title renders escaped.

**Title safety in Render (Gno security guide #10 — Render input is
attacker-controlled).** Titles are user input. `CreateEscrow` rejects
`\n` and `\r` in titles, so a title can never break out of its line.
`Render` must additionally escape the pipe character (`|` → `\|`) so a
title cannot break a Markdown table, if Backend renders the board as
a table; if Backend renders the board as a list, the escape is still
required wherever a title is interpolated into Markdown structure.
Backend records the exact escaping in the code comment; QA has a test
for a title containing `|` and `[` (§5.1).

**Errors** — Gno has no custom errors. Failures are `panic("tavern:
...")` with a stable message prefix per failure (see list below). A
panic aborts the whole transaction and rolls back every state change
the call made — so a failed `Release` can never leave a deal in a
half-released state. Panic messages (Backend must use exactly these
strings; QA matches on them):

```
tavern: must be a direct wallet call
tavern: deposit must be a direct wallet call
tavern: this call does not accept payment
tavern: invalid address
tavern: duplicate role
tavern: price must be positive
tavern: invalid title
tavern: unknown deal
tavern: invalid state (want <X>, have <Y>)
tavern: only the buyer can deposit
tavern: only the arbiter can refund
tavern: only the buyer or arbiter can release
tavern: deposit requires exactly <price> ugnot
tavern: invalid limit
tavern: invalid offset
```

(`<price>`, `<X>`, `<Y>` are filled in with the actual values; state
names render as words, e.g. `"want Funded, have Created"` — verified
in v1. If Backend finds a message needs rewording, the new wording
goes in this doc as an amendment — the test suite matches the doc, not
the code.)

**Retired v1 panic strings (must NOT appear in v2 code — grep gate,
§8).** `escrow: not initialized yet`, `escrow: already initialized`,
`escrow: only the deployer can initialize` — all three die with
`Initialize` (§1.6). The whole `escrow: ` prefix is retired with
them.

**Open doc item (1) from the reference build — RESOLVED here.**
`DESIGN.md` v1 §2.6 listed `escrow: not initialized yet`, but no code
path in `escrow.gno` emitted it (confirmed by grep 2026-12-09; the
test file documented it as a DEAD STRING, header item (e)). Resolution:
**drop the string.** The state-before-role fix (landed 2026-12-09,
28/28 green) already made pre-`Initialize` calls report the real
problem via `escrow: invalid state (want Created, have
Uninitialized)` — more informative than a generic "not initialized"
message — and in v2 the `Uninitialized` state no longer exists at
all, so the string has no meaning left. The §5.4 coverage gate ("every
panic string has a triggering test") is therefore satisfiable again:
every string in the §2.6 list above has a test; no listed string is
unemittable.

**Open doc item (2) from the reference build — RESOLVED here.**
`escrow_test.gno` header [VERIFY] item (b) still said "OPEN" and that
`TestDepositRejectsBeforeInitialize` / `TestCallsRejectBeforeInitialize`
were "LEFT FAILING as written until the parent decides". The decision
was made and the fix landed (state-before-role, 2026-12-09) — all 28
tests pass (PM re-ran twice). The header comment is updated to
RESOLVED alongside this design (see Amendment Log, §11). Those two
v1 tests are superseded by the v2 test plan (§5) — `Initialize` no
longer exists, so there is no pre-`Initialize` state to test; the
equivalent v2 coverage is the `tavern: unknown deal` tests. QA does
not patch the v1 tests in place; QA writes the v2 suite from §5.

### 2.7 The Gno-native money rules (carried from v1 — read before writing any function)

These are the points where a Solidity-to-Gno port silently breaks if
you copy the Solidity logic. Each is grounded in docs or live realms.
Nothing here changed from v1 except that every rule now applies
**per deal `id`**.

1. **The send envelope is read, not received.** There is no `payable`,
   no `msg.value`. Coins attached to a `MsgCall` land on the realm
   address *before* the function body runs, and the function reads them
   with `unsafe.OriginSend()` (a `chain.Coins` value). `Deposit(id)`
   must check: `len(sent) == 1 && sent[0].Denom == "ugnot" &&
   sent.AmountOf("ugnot") == price[id]`. Not `>=`, not `>`: `>=`
   silently accepts overpayment and strands the excess (there is no
   sweep function — §7). The check is per deal: the envelope is
   compared against `price[id]`, never against any other deal's price
   and never against a global.
2. **Never trust `OriginSend` from a non-direct caller — the MsgRun
   trap.** `cur.Previous().IsUser()` is true for BOTH a direct wallet
   call (`MsgCall`) AND a user-run ephemeral script (`gnokey maketx
   run`, path `gno.land/e/...`). In a `MsgRun` the coins attached to the
   transaction stay with the sender — they never reach this realm —
   while `OriginSend()` still reports them. A script could therefore be
   credited for a deposit it never paid (a documented training ground
   in the Gno security material, rule B05). The fix, per
   docs.gno.land Effective Gno: use `cur.Previous().IsUserCall()`,
   which is true ONLY for a direct `MsgCall` from an EOA. **`Deposit`
   MUST require `IsUserCall()` before reading `OriginSend()`, and
   `CreateEscrow` MUST require it too (§2.5).** This check is the
   single most Gno-specific security requirement in this design; QA
   has a dedicated regression test for it (§5.1).
3. **Caller identity is `cur.Previous().Address()`.** For a direct user
   call, `Previous()` is the caller's user realm and its address is the
   `g1...` signer. `unsafe.OriginCaller()` is the transaction's origin
   signer (the `tx.origin` analogue) — do NOT use it for role checks:
   a realm calling us would pass `OriginCaller` as its user's address
   while `Previous()` is the realm itself. Role checks use `Previous()`
   only — and read the roles from deal `id`. `OriginCaller` is used in
   exactly one place: `init`, to record the deployer (the observed
   live-realm pattern).
4. **Payouts go through the Banker; the recipient's code never runs.**
   `banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", price[id])})`
   (two-arg form verified in v1 at toolchain v1.8.1). Sending coins
   is a bank balance move, not a call into the recipient: there is no
   `receive()`/`fallback()` to re-enter through. The DAO-style
   reentrancy class is therefore structurally absent in Gno — but see
   §2.8: CEI ordering is still specified, because a future edit or a
   cross-realm callback must never be able to observe a stale state.
5. **A panic rolls back everything.** Unlike a Solidity `call` that can
   return `false` while state changes persist, a Gno panic aborts the
   transaction and reverts all state changes in it. So if `SendCoins`
   panics (e.g. insufficient balance — impossible while I8 holds), the
   state flip to `Released` is reverted with it. There is no
   "check the boolean return" step: `SendCoins` either succeeds or the
   transaction dies. Backend must NOT wrap payouts in any
   recover/ignore-errors helper.
6. **Anyone can bank-transfer coins TO the realm address.** Gno has no
   `receive()` to reject plain transfers — `gnokey maketx send` to the
   realm's `g1...` address succeeds. Stray ugnot can therefore arrive
   without any realm function running. Invariant I8 is written to
   survive this (aggregate form), `Render` shows counts (not a balance
   claim), and there is deliberately no sweep function in v2 (§7).
   `Deposit(id)` must not credit stray transfers: it credits ONLY the
   `OriginSend` envelope of its own transaction, against `price[id]`.

### 2.8 Security patterns used — and why each is needed here

| Pattern | Where | Why here |
|---|---|---|
| **Checks-Effects-Interactions (CEI)** | `Release(id)`, `Refund(id)`: check caller + state → set deal state to terminal + `totalPaid = price[id]` + `openCount--` → `SendCoins` last | The DAO, 2016, ~$60M (`security.md` §1): funds sent *before* state was updated, recipient re-entered and withdrew repeatedly. In Gno the recipient's code does not run on receipt (§2.7.4), so CEI is defence-in-depth rather than the sole defence — but the ordering is still specified so the property holds even if a future edit adds a cross-realm call. |
| **`IsUserCall()` payment guard** | `Deposit(id)` (before reading `OriginSend`); `CreateEscrow` (buyer must be an EOA) | The MsgRun trap (§2.7.2): `IsUser()` is true for ephemeral scripts whose coins never arrive. Without this check, an attacker is credited for a deposit they never paid, then `Release` pays the seller real money. This is the Gno analogue of the `tx.origin`/phishing class — the check that must never be "simplified" to `IsUser()`. |
| **Exact-envelope check, per deal** | `Deposit(id)`: one coin, denom `ugnot`, amount `== price[id]` | Overpayment strands funds (no sweep, §7); underpayment breaks I8. Exact equality against the *named deal's* price keeps the aggregate invariant to one line per deal. Also rejects multi-denom envelopes and wrong-denom sends outright. |
| **Reject payment on non-payable calls** | `CreateEscrow`, `Release`, `Refund`: panic if `len(OriginSend()) != 0` | A caller attaching coins to `Release` would otherwise strand them in the realm (the payout sends exactly `price[id]`, the attached coins stay). Fail closed, loudly. |
| **Role checks on `Previous()`, read from deal `id`** | all access checks | `OriginCaller` is the `tx.origin` analogue (`security.md` §2, §7): a caller realm could present a victim's origin address. All checks use the immediate caller — and the roles they check against are the ones stored in deal `id`, never a global, never another deal's roles. This is the new I9-critical rule: a role check that reads the wrong deal is a cross-deal privilege escalation. |
| **Panic with stable messages, not silent failure** | all reverts | Gno has no custom errors; `panic("tavern: ...")` aborts the tx and rolls back state (§2.7.5). Stable prefixes let the frontend show "Only the arbiter can refund" instead of a raw abort, and let QA match on the message. |
| **No arithmetic on money** | whole realm | Amounts are compared, never added/divided, except `totalPaid = price[id]` (assignment, not arithmetic) and `openCount++/--` (a count, not money). There is no division anywhere in the funds path, so there is no rounding direction to get wrong (`security.md` §8) and no overflow surface: `int64` comparisons cannot overflow. The only division is ugnot→GNOT display math in `Render` (display only). |
| **Immutability by construction** | whole realm | No setters, no admin functions, no second `Initialize` (it no longer exists). Realms are immutable on Gno by platform design (new version = new path), so there is no proxy/upgrade attack surface at all (`security.md` §2, Parity 2017 — structurally absent here). The trust model is "the code is the deal". |
| **No oracle, no price feed, no signature** | — (absence is a design decision) | The three largest loss classes after access control are oracle manipulation, flash-loan price moves, and signature replay (`security.md` §3, §4, §7). This realm has no price input, no signature, and no external call except the Banker payout — so all three classes are structurally absent. Worth stating, because "we don't have that attack surface" is a claim QA should verify by reading the import list (which must contain only stdlib + the §3.1 store — §3.3). |
| **No reentrancy guard needed — and why** | — (absence is a design decision) | Solidity needed `nonReentrant` because `call` invokes recipient code. Gno `SendCoins` moves bank balances without invoking recipient code (§2.7.4), so there is no re-entry point to guard. Backend must NOT invent a mutex/lock var: it would be dead code that a reviewer has to disprove. If the §9 [VERIFY] on `SendCoins` is ever overturned, the design comes back here before any code changes. |
| **Bounded reads (new in v2)** | `ListOpenIDs` (MAX_SCAN = 500, limit ≤ 50); `Render` (20 newest open) | An unbounded scan over the board is a DoS vector: a griefing creator could pin thousands of junk tabs and make every board read expensive. The caps make read cost independent of board size (I12). |
| **Render escaping (new in v2)** | `Render` escapes titles (§2.6) | Titles are attacker-controlled input rendered as Markdown to every board visitor (G3 #10). A title must never be able to inject a link, a heading, or a table break. |

### 2.9 Invariants (the realm must hold these in every reachable state)

I1–I6 are the v1 invariants, restated with **per-deal scope** — the
statements are the same, the quantifier is new ("for every deal `i`").
I7–I12 are new in v2. Each is stated precisely enough to be asserted
in code or in a test.

- **I1 — Balance conservation, per deal (stray-tolerant form).**
  For every deal `i`: `totalPaid[i] <= price[i]` always;
  `totalPaid[i] == price[i]` iff `state[i]` is `Released` or
  `Refunded`; `totalPaid[i] == 0` otherwise. The realm never *sends*
  more than `price[i]` for deal `i` in total across its lifetime, and
  never *owes* more than it holds for deal `i`.
- **I2 — No double-spend / terminal states are absorbing, per deal.**
  Once `state[i]` is `Released` or `Refunded`, no sequence of calls
  can change the state of deal `i` or move any ugnot out of the realm
  for deal `i`. In particular `Release(i)` can succeed at most once
  and `Refund(i)` at most once, and never both.
- **I3 — Access control, per deal.** `Deposit(i)` succeeds only when
  the caller is `buyer[i]` (and a direct EOA call, §2.7.2);
  `Refund(i)` succeeds only when the caller is `arbiter[i]`;
  `Release(i)` succeeds only when the caller is `buyer[i]` or
  `arbiter[i]`; `CreateEscrow` records the caller as the buyer of the
  deal it creates. No other address can move the state machine or the
  funds of deal `i`, in any state, in any call sequence, via `MsgCall`
  or via `MsgRun`.
- **I4 — Exact payout, per deal.** On `Release(i)`, the seller's
  balance increases by exactly `price[i]` and nobody else's does; on
  `Refund(i)`, the buyer's balance increases by exactly `price[i]` and
  nobody else's does. No dust, no fee, no rounding — there is no
  division anywhere in the funds path.
- **I5 — State/funds consistency, per deal.** The realm never owes
  `price[i]` while deal `i` is in `Created` (deposit is the only inflow
  that transitions the deal, and it transitions atomically in the same
  call), and never pays out for deal `i` after `Released` / `Refunded`
  (the payout is the transition's effect, in the same call). Roles and
  price of deal `i` are immutable after `CreateEscrow`: no call
  sequence can change `buyer[i]`/`seller[i]`/`arbiter[i]`/`price[i]`/
  `title[i]` once set.
- **I6 — Payment-envelope integrity, per deal.** `Deposit(i)` credits
  exactly the `OriginSend` envelope of its own transaction and nothing
  else: stray bank transfers to the realm address never change any
  deal's state, never count toward any `price`, and are never paid out.
  `Release(i)`/`Refund(i)`/`CreateEscrow` accept zero attached coins —
  any attached coins abort the call with no state change.
- **I7 — ID allocation (new).** Deal IDs are dense and monotonic from
  1: the `k`-th created deal has ID `k`; `DealCount() == nextID - 1`
  (when `nextID > 0`); an ID is never reused, never 0, never negative;
  `DealExists(id)` is true iff `1 ≤ id < nextID`. `nextID` never
  decreases.
- **I8 — Aggregate conservation (new).** Let `F` be the set of deals
  in `Funded` state. At all times: realm bank balance `≥ Σ price[i]`
  over `i ∈ F` (not `==`, because anyone can bank-transfer stray
  ugnot to the realm — §2.7.6 — and that dust is not the realm's to
  spend: payouts always send exactly `price[i]`). Total ever sent out
  by the realm `= Σ totalPaid[i] = Σ price[i]` over terminal deals.
  The realm never owes more than it holds in aggregate.
- **I9 — Per-deal isolation (new; the hard part, §1.3).** A successful
  call naming deal `j` mutates only deal `j`: for all `i ≠ j`, every
  field of deal `i` is unchanged, and no ugnot moves for deal `i`.
  Funds paid out for deal `j` come only from deal `j`'s deposit (via
  I8: the payout is `price[j]` from a balance that contains at least
  `price[j]` for deal `j` while funded).
- **I10 — Open-set consistency (new).** `OpenCount()` equals the
  number of deals in `Created` or `Funded`. `ListOpenIDs(0, 50)`
  returns exactly those deals' IDs (within the MAX_SCAN window),
  newest first, with no duplicates and no terminal deals. A deal
  enters the open set exactly at `CreateEscrow` and leaves it exactly
  at `Release`/`Refund`; `Deposit` does not change membership.
- **I11 — Creation integrity (new).** `CreateEscrow` succeeds only
  when the caller is a direct EOA call, seller/arbiter are valid
  addresses, buyer/seller/arbiter are pairwise distinct, `price > 0`,
  the title is 1–80 bytes (amendment A14) with no newline/CR, and no coins are
  attached. The created deal starts in `Created` with `totalPaid = 0`,
  and no funds move in the creating transaction.
- **I12 — Bounded discovery (new).** `ListOpenIDs` examines at most
  `MAX_SCAN = 500` deals and returns at most `limit ≤ 50` IDs; it
  never panics on any `offset` (out-of-range offset returns `""`);
  it panics only on `limit` outside 1–50 and on negative `offset`.
  `Render` lists at most the 20 newest open deals and never panics on
  any path, any board size, or any title.


---

## 3. Architecture

### 3.1 File layout

```
gnome-tavern/                  # entry workspace (this repo-to-be)
├── DESIGN.md                  # this file (System Analyst)
├── gnomod.toml                # module = "gno.land/r/dev/taverntab" locally;
│                              #   rewritten to gno.land/r/<g1-addr>/taverntab at deploy time (§4.4)
│                              #   gno = "0.9" (pinned toolchain v1.8.1 — §3.2)
├── taverntab.gno              # THE realm: Deal struct, store, init, CreateEscrow,
│                              #   Deposit, Release, Refund, getters, ListOpenIDs, events.
│                              #   Target: <400 lines incl. comments.
├── render.gno                 # Render(path string) string (may live in taverntab.gno if
│                              #   Backend prefers one file — the split is a style choice, not a spec)
├── taverntab_test.gno         # unit tests (QA, TDD — written before taverntab.gno)
├── filetests/
│   └── taverntab_filetest.gno # golden end-to-end test: Create → Deposit → Release (§5.3)
├── frontend/                  # dApp (Frontend) — see §6
│   ├── package.json           # @gnolang/gno-js-client 4.1.0, @adena-wallet/sdk 0.1.3 (v1-verified)
│   ├── src/
│   │   ├── lib/
│   │   │   ├── config.ts      # realm path + RPC, keyed by network (dev vs onyx-1)
│   │   │   ├── gno.ts         # gno-js-client setup, qeval read helpers (single-value parsers)
│   │   │   ├── realm.ts       # board reads: DealCount/OpenCount/ListOpenIDs/deal getters
│   │   │   ├── wallet.ts      # Adena connect + DoContract writes (reuse v1, extended)
│   │   │   └── format.ts      # ugnot <-> GNOT helpers, BigInt only (1 GNOT = 1_000_000 ugnot)
│   │   ├── components/
│   │   │   ├── ConnectButton.tsx  # Adena connect/disconnect, address + network
│   │   │   ├── Board.tsx          # open tabs list, paginated (§6)
│   │   │   ├── CreateTabForm.tsx  # the create write (§6)
│   │   │   ├── TabDetail.tsx      # one tab: state, parties, actions by role (§6)
│   │   │   └── TxStatus.tsx       # signing → confirming → confirmed / failed
│   │   ├── main.ts / styles.css / index.html
│   ├── scripts/test-e2e.ts    # Node e2e driver (extend v1's 12/12 driver to the board flow)
│   └── README.md              # how to run (Frontend owns this file)
└── README.md                  # how to run the realm (Backend owns this file:
                               #   toolchain version, gnodev flow, gnokey commands, realm address)
```

**v1 → v2 file renames (Backend does these as the first commit, before
any logic change):** `escrow.gno` → `taverntab.gno`,
`escrow_test.gno` → `taverntab_test.gno`, package `escrow` →
`taverntab`, `gnomod.toml` module → `gno.land/r/dev/taverntab`. The
rename is mechanical; the logic rewrite follows it (TDD, §5). The v1
files are kept in the knowledge base
(`~/workspace/bounty-hunters/web3-knowledge/reference-gno-realm/`) —
**do not modify the reference.**

**The deal store (Backend decision, recorded as an amendment).**
Deals must be stored ordered by ID with lookup by ID and
newest-first iteration bounded by MAX_SCAN. Two candidate
implementations, in preference order:

1. **Primary: `avl.Tree`** (Gno stdlib, the store the `boards` realm
   uses for ordered posts). Keys are decimal ID strings; values are
   `Deal` structs (or `*Deal` if the tree's API requires it — Backend
   records the exact form). [VERIFY: `avl` import path and `Set`/`Get`
   signatures at the pinned toolchain v1.8.1; and that persisted
   `Deal` values round-trip through the tree.] **FAILED — amendment
   A11 (9 Dec 2026): there is no `avl` in the v1.8.1 stdlib, and the
   only AVL in the tree (`gno.land/p/nt/avl/v0`) is forbidden here.
   The shipped store is the fallback below.**
2. **Fallback: `map[int64]Deal` + append-only `[]int64` of IDs in
   creation order.** Pure Go, no new imports, always implementable.
   `ListOpenIDs` scans the ID slice downward. If the primary fails
   its [VERIFY], Backend switches to the fallback with no design
   change — the interface contract (§2.5) does not depend on the
   container. **This is what ships (amendment A11).**

Either way: no other store, no second realm, no `gno.land/p/...`
dependency for the store. If Backend finds itself importing anything
from `gno.land/p/`, that is a scope alarm — stop and re-read §7.

**Dependency discipline:** the only imports are Gno stdlib —
`chain`, `chain/banker`, `chain/runtime/unsafe`, `strconv`, `strings`
(title validation / Render escaping), and `testing` in tests. No
`avl` import — amendment A11: the primary store failed its [VERIFY],
so the fallback ships. **Zero `gno.land/p/...` imports in v2.**

### 3.2 Toolchain pins (Backend records the exact versions on first run)

- Pinned from the reference build: **gno v1.8.1**
  (`GNOROOT=$HOME/.gno/src`), `gno = "0.9"`, Node v24.22.1.
  `gno version` output goes in `README.md`; every [VERIFY] in §9 is
  resolved against that version. Do not float on `master`, and do not
  re-pin without a recorded reason — the v1 [VERIFY] resolutions
  (Banker two-arg form, `chain.Emit` arity, `init` signature,
  `IsUserCall` semantics, `revive`-vs-`recover` split) were all
  resolved on v1.8.1 and must not be re-proven on a new toolchain
  inside a 9-day build.
- `gno fmt ./...`, `gno lint ./...`, `gno test ./...` before every
  commit. Working invocation on this VM (v1-verified):
  `export PATH="$PATH:$HOME/.gno/bin" GNOROOT="$HOME/.gno/src"; gno test -v .`
  (from the realm dir). `gno run` is for one-off expression checks
  only — it cannot exercise crossing functions; use `gno test` or a
  filetest for those.
- No Ignite CLI in this repo. The official `gno`/`gnokey`/`gnodev`
  trio is the reference flow and the one the docs' commands assume.

### 3.3 Deployment (local first; testnet gated)

- Local: `gnodev .` from the realm directory — single-node chain,
  hot reload on save, gnoweb at `http://localhost:8888`, every key in
  the local `gnokey` keybase auto-funded (no faucet). Chain id `dev`,
  RPC `http://localhost:26657`.
- Testnet (Onyx, current): chain id `onyx-1`, RPC
  `https://rpc.onyx.testnets.gno.land:443`, faucet
  `https://faucet.gno.land` (pick Onyx), gnoweb at
  `https://onyx.testnets.gno.land`. Deploys cost gas (floor 1 ugnot /
  1000 gas) + a storage deposit of 100 ugnot per byte of code/state.
  **Testnet deploy happens ONLY when the PM gates it (§4.4) — not
  before the design review + QA gate pass.**
- The deploy key needs faucet funds first; verify with
  `gnokey query bank/balances/<g1-addr> -remote <rpc>` before spending
  anything on a deploy. Deploy keys are dev-only; never reuse a
  mnemonic holding real funds, never commit keys or mnemonics.
- **Name-collision check (D1):** the testnet realm path is
  `gno.land/r/<deployer-g1>/taverntab` — the deployer-address namespace
  makes a path collision impossible even though a `TavernEscrow` realm
  already exists on Onyx. The *name* Tavern Tab is what must stay
  distinct, and it is.

---

## 4. Local run flow

The whole loop a developer runs, in order. This is the acceptance
rehearsal (§8) and the demo script.

```bash
# 0. Toolchain (pinned — §3.2; record `gno version` in README.md)
export PATH="$PATH:$HOME/.gno/bin" GNOROOT="$HOME/.gno/src"
gno version && gnokey version && gnodev --help

# 1. Format, lint, test (must be green before any deploy)
gno fmt ./...
gno lint ./...
gno test -v ./...

# 2. Terminal A — local devnet (chain id dev, auto-funded keys, gnoweb :8888)
gnodev .

# 3. Terminal B — keys + board flow (devnet)
gnokey add buyer            # repeat for seller, arbiter (3 keys)
gnokey list                 # note the g1... addresses
# Create tab #1 (buyer creates; returns id 1; no coins attached):
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "CreateEscrow" \
  -args "<seller-g1>" -args "<arbiter-g1>" -args "1000000" -args "Fix my landing page" \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid dev -remote http://localhost:26657 buyer
# Fund it (buyer, exact price):
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Deposit" \
  -args "1" -send "1000000ugnot" \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid dev -remote http://localhost:26657 buyer
# Settle it (buyer or arbiter):
gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Release" \
  -args "1" \
  -gas-fee 2000ugnot -gas-wanted 2000000 -chainid dev -remote http://localhost:26657 buyer
#    verify: gnokey query bank/balances/<seller-g1> ; re-read the board via gnoweb
#    and via: gnokey query vm/qeval --data "ListOpenIDs(0, 10)" ... (see README.md)

# 4. Terminal C — frontend against the local realm
cd frontend && npm install && npm run dev
#    open http://localhost:3000, connect Adena (local dev network),
#    create a tab, deposit the exact price, watch it flip to Funded,
#    release it, watch it leave the board.
```

- **Demo price suggestion:** `1000000ugnot` (= 1 GNOT) — big enough to
  see, small enough to be obviously play money; PM confirms. On the
  devnet the keys are auto-funded, so the amount is a display choice,
  not a funding constraint. Demo tab title suggestion: `"Fix my
  landing page"` (a realistic tab, not "asdf").
- **Gas flags:** `-gas-wanted` caps gas; `-gas-fee` is the whole fee in
  `ugnot` (fee / gas-wanted must reach the floor of 1 ugnot per 1000
  gas). Use `-simulate only` first to size them if a call fails on gas.
  Exact numbers above are starting points from the v1 docs, not gospel —
  Backend records the working values in `README.md`. **New in v2:**
  record gas for `CreateEscrow` and `ListOpenIDs` too (Data Analyst
  input — per-deal storage cost is the new number that matters).
- **gnoweb is the zero-frontend demo path.** Every realm page has
  Content (Render output — now the board), Source (the `.gno` files),
  and Actions (a form per exported crossing function + the equivalent
  `gnokey` command pre-filled, callable from the browser via Adena).
  If the custom frontend slips, the demo still works on gnoweb —
  Frontend should verify this path first, before building the app.
- If any step fails, the failure is reported with the exact command and
  output — no "it works on my machine" without the log.

### 4.4 Testnet deploy (GATED — not part of this design step)

Testnet deploy is a separate, PM-gated step that happens ONLY after the
design review + QA gate pass. When (not now) it runs:

```bash
# 1. Faucet: https://faucet.gno.land — paste deployer g1..., pick Onyx, wait for arrival
gnokey query bank/balances/<deployer-g1> -remote https://rpc.onyx.testnets.gno.land:443

# 2. Rewrite the module path to the deployer namespace (tests run FIRST, while it is still gno.land/r/dev/taverntab)
#    sed -i 's|gno.land/r/dev/taverntab|gno.land/r/<deployer-g1>/taverntab|' gnomod.toml

# 3. Deploy (one addpkg transaction)
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<deployer-g1>/taverntab" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -max-deposit 400000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <deployer-key-name>
#    then: check https://gpas.latest.testnets.gno.land for the package verdict if the
#    package is not enabled within ~a minute; browse at
#    https://onyx.testnets.gno.land/r/<deployer-g1>/taverntab
# 4. Seed the board: create 2–3 realistic demo tabs on Onyx (PM confirms titles/prices),
#    fund one, leave one Created — so a judge opening the board sees a live board, not an empty one.
```

- Packages on Gno are immutable: a redeploy after a fix is a NEW path
  (e.g. `taverntab2`), never an overwrite. Budget for that in the demo
  script — the frontend's realm path is config, not code (§6).
- **Do not register, submit, or deploy anything for the hackathon in
  this phase.** This design step does not authorise any of it; the
  hackathon submission (DoraHacks form, repo publication, video) is a
  separate PM decision after the build gates pass.

---

## 5. Test plan (QA owns this — tests written FIRST, per TDD)

QA writes the tests from this section before Backend writes
`taverntab.gno`. The test list below reads as the spec; if a test here
cannot be written, the spec (§2) is ambiguous and comes back to the
System Analyst. **The v1 suite (`escrow_test.gno`, 28 tests) is NOT
patched in place — it is superseded.** Its per-function logic is
reused with an `id` parameter; its `Initialize` tests (v1 §5.1 #1–6),
its pre-`Initialize` tests, and its global-getter tests are retired
with `Initialize` (§1.6). The harness patterns carry over unchanged
(§5.0): `(cur realm, t *testing.T)` signatures, `SetRealm` per test,
`IssueCoins`/`SetOriginSend` payment simulation with envelope reset,
`resetState()` reassigning ALL globals (now: `deployer`, `nextID`,
the deals store, `openCount`), `revive` for crossing-function panics
vs `defer`/`recover` for plain functions, `mustPanic`/`mustNotPanic`
helpers, named actors as `address("g1...")` literals.

### 5.0 What carries over from v1 (do not re-derive)

- `init()` behaves differently in tests: `OriginCaller` is empty while
  a unit test's `init` runs, so tests set `deployer` explicitly via
  `resetState()`; the `init`-records-deployer behaviour is verified on
  `gnodev`/testnet instead (§5.4).
- No fuzzing in `gno test`. Substitute: table-driven unit tests over
  edge values + exhaustive small-sequence enumeration (§5.3).
- Filetests are **BLOCKED** on this VM (v1 header [VERIFY] (f):
  the runner tries to download the realm from the mainnet RPC and
  fails on TLS through the egress proxy; the setup failure returns if
  filetests are restored). The filetest below is specified so it can
  be written the moment the blocker clears — but the unit suite in
  §5.1 is the gate, not the filetest. QA records the deviation, as v1
  did; nobody "fixes" a red filetest by deleting it silently.
- Events cannot be asserted from unit tests (no API — v1 header
  [VERIFY] (d)). Events are verified only via `gnodev` §5.4 (tx logs)
  until filetests are unblocked.

### 5.1 Unit tests — `taverntab_test.gno`

Helpers (new): `setupDeal(cur, t) int64` — create one deal as buyer
(price `testPrice`, seller/arbiter fixtures) and return its id;
`setupFunded(cur, t) int64` — create + deposit; `checkDealInvariants(t,
id)` — asserts I1/I2/I5 for one deal after a step; `checkAggregate(t)`
— asserts I8 (sum of `totalPaid` over terminal deals, `openCount`
vs a manual count).

**CreateEscrow:**
1. `TestCreateEscrowAssignsIDOne` — fresh board: `DealCount() == 0`,
   `NextID() == 1`, `OpenCount() == 0`. Buyer creates → returns 1,
   `DealCount() == 1`, `NextID() == 2`, `OpenCount() == 1`,
   `DealExists(1)`, getters return the args, state `Created`,
   `DealTotalPaid(1) == 0`.
2. `TestCreateEscrowAssignsSequentialIDs` — three creates → ids 1, 2,
   3; `DealCount() == 3`; no id reused (I7).
3. `TestCreateEscrowRejectsNonDirectCaller` — code-realm caller →
   panic `tavern: must be a direct wallet call`; no deal created.
4. `TestCreateEscrowRejectsAttachedCoins` — any non-empty `OriginSend`
   → panic `tavern: this call does not accept payment`; no deal created.
5. `TestCreateEscrowRejectsInvalidAddress` — empty/invalid seller,
   empty/invalid arbiter → panic `tavern: invalid address`.
6. `TestCreateEscrowRejectsDuplicateRole` — seller == caller (buyer),
   arbiter == caller, seller == arbiter → panic `tavern: duplicate role`.
7. `TestCreateEscrowRejectsNonPositivePrice` — price 0 and negative →
   panic `tavern: price must be positive`.
8. `TestCreateEscrowRejectsInvalidTitle` — empty title, 81-char title,
   title with `\n`, title with `\r` → panic `tavern: invalid title`.
   (81 chars: build the string in the test; the boundary is 80.)
9. `TestCreateEscrowMovesNoFunds` — realm balance unchanged by creation
   (assert via the test banker); `totalPaid` 0 (I11).

**Deposit (per deal; v1 #7–13 adapted with `id`):**
10. `TestDepositMovesToFunded` — buyer, exact `price[id]` envelope →
    deal `Funded`, `DealTotalPaid(id) == 0`, `OpenCount` unchanged.
11. `TestDepositRejectsNonBuyer` — seller, arbiter, stranger →
    panic `tavern: only the buyer can deposit`.
12. `TestDepositRejectsWrongValue` — table-driven: `price-1`, `price+1`,
    `0`, max `int64` → panic `tavern: deposit requires exactly ... ugnot`.
13. `TestDepositRejectsWrongDenomOrMultiCoin` — non-`ugnot` denom, two
    coins → panic (same message as #12).
14. `TestDepositRejectsTwice` — second deposit → panic
    `tavern: invalid state` (already `Funded`).
15. `TestDepositRejectsUnknownDeal` — id 0, id −1, id `== nextID`,
    id `nextID + 100` → panic `tavern: unknown deal`; nothing changes.
16. **`TestDepositRejectsMsgRunCaller` (the B05 regression test)** —
    code-realm caller with `OriginSend` exactly `price` → panic
    `tavern: deposit must be a direct wallet call`, deal stays
    `Created`, no funds credited. (v1 #13, carried over — the test
    that proves §2.7.2.)
17. `TestDepositWrongDealPrice` — two deals with different prices;
    depositing deal 2's price into deal 1 → panic (exact-value check
    reads `price[1]`, not `price[2]`). This is the cross-deal
    amount-confusion test (I9).

**Release / Refund (per deal; v1 #14–26 adapted with `id`):**
18. `TestReleaseByBuyerPaysSeller` — buyer releases → deal `Released`,
    `totalPaid == price`, seller balance `+price`, `OpenCount` decremented.
19. `TestReleaseByArbiterPaysSeller` — same, called by arbiter.
20. `TestReleaseRejectsSellerOrStranger` → panic
    `tavern: only the buyer or arbiter can release`.
21. `TestReleaseRejectsBeforeFunding` — in `Created` → panic
    `tavern: invalid state`.
22. `TestReleaseRejectsTwice` / `TestReleaseRejectsAfterRefund` →
    panic `tavern: invalid state` (proves I2 per deal).
23. `TestReleaseRejectsAttachedCoins` → panic
    `tavern: this call does not accept payment`, deal stays `Funded`.
24. `TestReleaseRejectsUnknownDeal` → panic `tavern: unknown deal`.
25. `TestRefundByArbiterPaysBuyer` — arbiter refunds → deal `Refunded`,
    buyer balance `+price`, `totalPaid == price`, `OpenCount` decremented.
26. `TestRefundRejectsBuyerOrSellerOrStranger` → panic
    `tavern: only the arbiter can refund`. (The buyer cannot refund —
    the deliberate asymmetry from v1; test it explicitly so nobody
    "fixes" it later.)
27. `TestRefundRejectsBeforeFunding` / `TestRefundRejectsTwice` /
    `TestRefundRejectsAfterRelease` → panic `tavern: invalid state`.
28. `TestRefundRejectsAttachedCoins` — same shape as #23 for `Refund`.
29. `TestRefundRejectsUnknownDeal` → panic `tavern: unknown deal`.
30. `TestReleasePaysOnlyItsOwnSeller` — two funded deals, different
    sellers; release deal 1 → seller 1 `+price[1]`, seller 2 unchanged,
    deal 2 still `Funded` (I9, the money version).

**Getters / listing / Render:**
31. `TestGettersPanicOnUnknownDeal` — every per-deal getter on id 0 /
    `nextID` → panic `tavern: unknown deal`.
32. `TestDealExistsBoundaries` — `DealExists(0) == false`,
    `DealExists(1) == true` after one create, `DealExists(2) == false`.
33. `TestListOpenIDsNewestFirst` — create 3 deals, fund #2, release #1
    → `ListOpenIDs(0, 10)` returns `"3,2"` (newest first, no terminal
    deal #1, no duplicates). (String comparison is exact — the CSV
    format is the contract.)
34. `TestListOpenIDsPagination` — 5 open deals; page (0,2) → `"5,4"`,
    page (2,2) → `"3,2"`, page (4,2) → `"1"`, page (5,2) → `""`.
35. `TestListOpenIDsRejectsBadLimitOffset` — limit 0, limit 51 →
    panic `tavern: invalid limit`; offset −1 → panic
    `tavern: invalid offset`. Limit 1 and 50 succeed.
36. `TestListOpenIDsEmptyBoard` — fresh board → `""`; `OpenCount() == 0`.
37. `TestOpenCountTracksLifecycle` — create ×2 (`OpenCount` 2) →
    deposit one (still 2) → release it (1) → refund the other (0).
    (Proves I10's counter half.)
38. `TestRenderShowsBoard` — `Render("")` contains the title, counts,
    and the open deals' titles/prices/state names; never panics on an
    empty board. `Render("deal/1")` shows deal 1's detail;
    `Render("deal/99")` and `Render("nonsense")` render without panic
    (board home / "no such tab").
39. `TestRenderEscapesTitle` — deal titled `"a|b [c]"` renders with the
    pipe escaped and no raw table break; `Render("")` still contains
    the deal. (Proves §2.6 escaping.)
40. `TestDeployerHasNoPowers` — deployer (as a stranger to a deal) calling
    `Deposit`/`Release`/`Refund` on it → the role panics, not a success.
    (Documents I3: the deployer is not a superuser.)

### 5.2 Table-driven edge values (replaces fuzz — §5.0)

One table test per amount-sensitive function, over
`{0, 1, price-1, price, price+1, maxInt64}` and, for the envelope,
`{wrong denom, two coins, empty envelope}`:

- `TestDepositAmountTable` — success iff amount `== price[id]` (and
  denom `ugnot`, single coin); panic otherwise. Run per deal id
  (two deals, different prices) so the table also covers #17's shape.
- `TestCreatePriceTable` — success iff `price > 0`.
- `TestTitleLengthTable` — titles of length `{0, 1, 80, 81}`:
  success iff `1 ≤ len ≤ 80`.

### 5.3 Invariant / sequence tests (replaces Foundry invariants — §5.0)

The property list is I1–I12 (§2.9); the enumeration is:

- `TestAllTwoCallSequences` — every ordered pair from
  `{Deposit, Release, Refund}` × `{buyer, seller, arbiter, stranger}`
  on ONE deal (v1 shape, with `id`), asserting after each call:
  `totalPaid ≤ price`, `totalPaid == price` iff terminal, state is
  one of the four values, and no successful payout happened from a
  terminal state.
- `TestCrossDealTwoSequences` (new — the I9 test) — two deals A and B
  (different buyers/sellers/prices); every ordered pair of
  (function × caller × deal) at depth 2, asserting after each call:
  the untouched deal's fields are byte-identical to before the call
  (all 8 fields + `openCount` contribution), and the aggregate
  invariant I8 holds (sum of `totalPaid` ≤ sum of prices; realm
  balance ≥ sum of `Funded` prices where the test banker can observe
  it). This is the test that would catch a global-role or
  wrong-deal-price bug.
- `TestAllThreeCallSequences` — same as v1, depth 3, restricted to
  the sequences that can still move state (create→deposit→release→*,
  create→deposit→refund→*, plus the double-call cases). If QA finds
  the full cross product too large, they enumerate all sequences of
  *distinct* functions × the two interesting callers per function and
  record the pruning rule here.
- `TestStrayCoinsDoNotChangeState` — bank-transfer ugnot directly to
  the realm address (`testing.IssueCoins(realmAddr, ...)` WITHOUT any
  function call), then assert: no deal's state changed, all
  `totalPaid == 0`, `Deposit` still requires exactly `price[id]`
  (the stray coins do not count toward it), and a subsequent `Release`
  still pays exactly `price[id]` (the stray dust stays in the realm —
  I8's stray-tolerant form). This is the test that proves §2.7.6 in
  aggregate form.

**What each layer proves (so nobody deletes a layer as "redundant"):**

| Layer | Proves | Cannot prove |
|---|---|---|
| Unit (§5.1) | Each function + each panic path, exactly, per deal | Multi-call sequences, cross-deal confusion |
| Table-driven (§5.2) | Exact-value, price, and title handling over the edge-value space | Call-order bugs |
| Sequence enumeration (§5.3) | Accounting holds across call sequences, incl. across deals (the deposit-A→release-B sequence is the exploit) | Properties not written down (I1–I12 are the list — if one is missing, the suite is blind to it) |
| Adversarial unit (#16) | The MsgRun/OriginSend trap specifically | Cross-realm reentrancy (structurally absent per §2.7.4, pending the §9 [VERIFY]) |
| Filetest (§5.3 below) | The golden happy path end-to-end, including events + storage delta, in the exact form the chain will run it | Anything not in the golden output |

**Filetest — `filetests/taverntab_filetest.gno`:** golden test for the
happy path, following the docs' filetest format (`// PKGPATH:`,
`// SEND: 1000000ugnot`, `package taverntab_test`, `func main()`, `//
Output:` / `// Events:` / `// Storage:` directives at the bottom).
It runs `CreateEscrow → Deposit(1) → Release(1)` in one `main`,
printing the deal state after each step, and asserts the exact output,
the emitted events, and the storage delta. Run with
`gno test -run "_filetest.gno" .`; update goldens with
`gno test --update-golden-tests .` only when the output change is
intended, never to make a red test green. **Blocked on this VM until
the §5.0 filetest [VERIFY] clears** — the unit suite remains the gate.

**Out of scope for QA in this build:** fork tests (no external
integration — nothing to fork against), Echidna/Medusa (EVM tools, not
applicable), formal verification, gas snapshot regression (record gas
used from `gnokey` output as evidence for the Data Analyst instead;
no pass/fail threshold — but DO record `CreateEscrow` and
`ListOpenIDs` gas, the two new numbers).

### 5.4 Coverage + manual verification

- Target: **every panic string in §2.6 has at least one test that
  triggers it**; every exported function has a success test and a
  rejection test. Line coverage: use `gno test --help` to check for a
  coverage flag [VERIFY]; if none exists, the panic-string + function
  matrix above IS the coverage gate — an untested panic string is a
  failing gate, not a footnote. **Additional grep gate (new in v2):**
  no retired v1 string (`escrow: ` prefix, `already initialized`,
  `not initialized yet`, `only the deployer can initialize`) appears
  in `taverntab.gno` — a match fails the gate.
- `gnodev` end-to-end check (QA + Backend together, after unit tests
  are green): fresh `gnodev`, three keys, `CreateEscrow` →
  `Deposit(1)` → `Release(1)`, seller balance `+price` verified via
  `gnokey query bank/balances/<seller>` and via the gnoweb board
  (`Render` shows the deal gone from the open list; `OpenCount`
  decremented). Second deal created in the same session to prove the
  board holds two tabs. This is the backstop for the balance
  assertions in §5.1 and the only place `init`'s deployer-recording is
  verified (it cannot be verified in unit tests — §5.0).


---

## 6. Frontend scope (Frontend Programmer owns this)

**One page: the Board.** Nothing else. The v1 contract (one read, one
write) becomes: one board read, three writes — because the demo flow
(create → fund → settle) needs all three, and all three are the same
call shape with different function names.

| Piece | What | Tech (v1-verified, reuse) |
|---|---|---|
| Wallet connect | Connect/disconnect button (Adena); shows address + network (dev / Onyx testnet); wrong-network state offers a switch | Adena wallet via `@adena-wallet/sdk` 0.1.3 + `window.adena.DoContract` for writes (v1 `wallet.ts` — extend, do not rewrite). No MetaMask/wagmi: this is not an EVM chain. Browser path still untested in a real browser (v1 open item 3) — the 3-step browser flow in `frontend/README.md` must be run with Adena installed and the buyer key imported before any demo. |
| **The board read** | Open tabs: `OpenCount()`, then `ListOpenIDs(offset, 10)` per page, then per-deal getters (`DealTitle`, `DealPrice`, `DealStateName`, `DealBuyer`, `DealSeller`, `DealArbiter`, `DealTotalPaid`) for each listed id. Plus `DealCount()` for the header ("N tabs pinned, M open") and the realm ugnot balance from the bank module by realm address. | Read-only evaluation (`vm/qeval` via gno-js-client 4.1.0; no wallet, no transaction, no prompt). Single-value getters only — reuse the v1 `gno.ts` qeval parsers (int / string / address). Refetch after every confirmed write — never optimistically show the new state before the receipt. |
| **Create write** | `CreateEscrow(seller, arbiter, price, title)` — seller/arbiter as `g1...` addresses typed or pasted by the user (prefill the demo arbiter/seller in the demo script, §6.4), price as integer GNOT input converted to ugnot `BigInt` at the boundary, title as free text (1–80 bytes — amendment A14; client-side length check with the same message as the chain panic). No send value. After receipt, derive the new id as `NextID() - 1` re-read from the chain (§2.5) and navigate to the new tab. | Adena `DoContract`, commit-mode broadcast; two distinct UI states — *signing* (wallet prompt open) vs *confirming* (mined, awaiting receipt); on receipt check success before updating the UI; user rejection gets its own copy — "You rejected the transaction — nothing was sent". |
| **Deposit write** | `Deposit(id)` — buyer only, exact `price[id]` attached as the send value (ugnot). The amount is read from `DealPrice(id)` just before signing (never hardcoded, never user-typed — the amount is not a user choice in this design). | Same call shape as create, with the send field set. |
| **Release / Refund writes** | `Release(id)` / `Refund(id)` — no send value. Shown only when the connected wallet is the deal's buyer/arbiter (release) or arbiter (refund) **and** the deal is `Funded`; otherwise hidden or disabled with a one-line reason ("Only the arbiter can refund this tab"). | Same call shape, no send. |
| Tx status display | Signing → confirming → confirmed (with tx hash + gnoweb/testnet explorer link) / failed (with the panic message if decodable — map `tavern: ...` strings to the one-line user copy in §6.1) / dropped (timeout path, not an infinite spinner) | `TxStatus.tsx` (v1, extend with the new panic strings) |
| Pagination | "Load more" / prev-next over the open list, page size 10, via `ListOpenIDs(offset, 10)`. When the board has more open tabs than one page, the pager is the only navigation — no infinite scroll, no client-side fetch-all. | `Board.tsx` |

### 6.1 Panic-message → user copy (Frontend maps these; the chain strings are §2.6)

| Panic | User-facing copy |
|---|---|
| `tavern: unknown deal` | "That tab doesn't exist (anymore)." |
| `tavern: invalid state (want ..., have ...)` | "That tab isn't in the right state for this — it may have just been settled." (refetch and show the current state) |
| `tavern: only the buyer can deposit` | "Only the buyer of this tab can fund it." |
| `tavern: only the buyer or arbiter can release` | "Only the buyer or the innkeeper can settle this tab." |
| `tavern: only the arbiter can refund` | "Only the innkeeper can refund this tab." |
| `tavern: deposit requires exactly ... ugnot` | "The deposit must be exactly the tab price — the app always sends the exact price, so if you see this, refetch the tab." |
| `tavern: invalid title` / `invalid limit` / `invalid offset` | Client-side validation should prevent these; show the chain message verbatim as a bug report ("please tell us — this shouldn't happen"). |
| `tavern: duplicate role` / `invalid address` / `price must be positive` | Form validation copy next to the offending field (validate client-side before signing; the chain is the backstop). |

### 6.2 Rules the frontend must follow

- All amounts are **integers in ugnot**; JS side use `BigInt`, never
  `number` or float math on money. `1 GNOT = 1,000,000 ugnot`;
  conversion lives in `format.ts` at the boundary only. The price
  input is integer GNOT (no decimals in the input — a tab costs whole
  GNOT in the UI; the chain accepts any positive ugnot, the UI does
  not offer fractions).
- The realm path lives in exactly one place: `frontend/src/lib/config.ts`,
  keyed by network (dev `gno.land/r/dev/taverntab` vs testnet
  `gno.land/r/<g1>/taverntab`). No realm path hardcoded in components.
- Reads never trigger a wallet prompt. If the app pops Adena just to
  show the board, the architecture is wrong.
- **No role is assumed from the URL.** The connected wallet's address
  is compared against the deal's on-chain roles on every render; the
  action buttons render from that comparison. A judge connecting a
  fresh wallet sees the board, can create a tab, and sees exactly the
  actions their address is entitled to — nothing else.
- **Fallback that must be verified first:** before building the app,
  Frontend confirms the whole demo works with NO custom frontend at
  all — gnoweb Content (the board Render) + Actions tab + Adena on the
  local devnet. That path is the demo backstop and the fastest way to
  prove the realm works; the custom app is a nicer skin on the same
  calls, not the only way to touch the realm.
- No login/SIWE, no token handling, no indexer, no price display, no
  history page, no search box (client-side filter over the current
  page only, if anything — the board is paginated by the chain, and a
  search that cannot see past page 1 is a lie). The playbook's cut list
  applies (`hackathon-playbook.md` §4).
- **Onyx wiring (new in v2 — v1 left it a placeholder).** The Onyx
  entry in `config.ts` must be completed with the real deployed realm
  path after the gated deploy (§4.4), and the demo must be run once
  against Onyx before the video is recorded. "Works on devnet" is not
  "works on the network the judges will open".

### 6.3 Interface contract (the frozen API — Backend + Frontend build against this, not against each other)

**Realm → Frontend (reads, all qeval, no wallet):**

```
DealCount()     -> int64            // total tabs ever pinned
NextID()        -> int64            // next id; fresh board = 1
OpenCount()     -> int64            // tabs in Created or Funded
DealExists(id)  -> bool             // 1 <= id < NextID()
DealBuyer(id)   -> address (g1...)  // panics "tavern: unknown deal" if absent
DealSeller(id)  -> address
DealArbiter(id) -> address
DealPrice(id)   -> int64 (ugnot)
DealState(id)   -> int (1 Created, 2 Funded, 3 Released, 4 Refunded)
DealStateName(id) -> string
DealTotalPaid(id) -> int64 (ugnot)
DealTitle(id)   -> string
Deployer()      -> address
ListOpenIDs(offset: int64, limit: int64) -> string   // "5,4,3" newest-first CSV; "" when empty
                                                     // limit 1..50, offset >= 0 (else panic)
Render(path)    -> string (Markdown; "" = board, "deal/<id>" = detail)
```

**Frontend → Realm (writes, all Adena `DoContract`, one `MsgCall` each):**

```
CreateEscrow(seller: address, arbiter: address, price: int64 ugnot, title: string) -> int64 (new id)
  send: none. caller becomes buyer. panics: direct-wallet / no-payment / invalid address /
  duplicate role / price must be positive / invalid title.
Deposit(id: int64)
  send: exactly DealPrice(id) ugnot. caller must be buyer, direct EOA. panics: direct-wallet /
  unknown deal / invalid state / only-buyer / exact-amount.
Release(id: int64)
  send: none. caller must be buyer or arbiter of deal id. panics: no-payment / unknown deal /
  invalid state / only-buyer-or-arbiter.
Refund(id: int64)
  send: none. caller must be arbiter of deal id. panics: no-payment / unknown deal /
  invalid state / only-arbiter.
```

**Events (off-chain record; frontend does not parse these for state):**
`EscrowCreated{id, buyer, seller, arbiter, price, title}`,
`Deposited{id, buyer, amount}`, `Released{id, seller, amount}`,
`Refunded{id, buyer, amount}` — `chain.Emit` key/value strings (§2.6).

**Render output (gnoweb):** board home lists at most the 20 newest open
tabs (id, title, price in GNOT, state name, three roles); deal detail at
`deal/<id>` shows one tab plus `totalPaid`; never panics.

### 6.4 Demo flow (90 seconds, one wallet — the video script)

One buyer wallet; seller and arbiter are prefilled addresses (second
and third keys, no action needed from them). The whole flow is visible
on the board:

1. **0:00–0:10 — the problem, board on screen.** "Hiring a stranger
   on the internet means paying first and hoping. Tavern Tab is the
   inn's board: money sits on the tab until the work is done." Board
   visible with open tabs.
2. **0:10–0:35 — create.** Connect Adena → "Pin a tab" → title
   "Fix my landing page", price 1 GNOT, seller + innkeeper prefilled
   → sign → tab #N appears on the board as `Created`. (The hard part,
   said out loud: "every tab is its own escrow — one tab's money can
   never pay another tab's seller.")
3. **0:35–0:55 — fund.** Open the tab → Deposit → sign → state flips
   to `Funded`, board still lists it. Seller balance unchanged
   (visible in the detail view's "paid so far: 0").
4. **0:55–1:20 — settle.** Release → sign → tab leaves the open
   board, detail shows `Released`, `totalPaid` 1 GNOT; seller balance
   `+1 GNOT` (show the before/after). One line: "If the work hadn't
   arrived, the innkeeper refunds it — same tab, same rule."
5. **1:20–1:30 — close.** Live URL + repo link on screen. End on the
   board, not on a roadmap.

Refund path is demoed in a second take with the arbiter key (not in
the 90-second main flow — it is the same call shape and the judges
can try it from the board).

---

## 7. Deliberately cut (out of scope) — and why

| Cut | Why |
|---|---|
| **Deadline / timeout** (auto-refund after N blocks if seller never delivers) | The #1 real-world escrow feature — and the #1 source of new bugs: block height is not a wall clock, and a timeout adds a state transition, a time dimension, and a liveness argument. The known limitation is documented instead: *if the buyer never releases and the arbiter never acts, funds sit in `Funded` forever — visible on the board.* That is honest and visible, and it is the first feature of v3. |
| **Milestone-based release** (split payment across milestones) | Adds arithmetic (bps splits, dust) to the payout path — the one place this design has none — and a live testnet MilestoneEscrow already explores it. Longer demo, weaker novelty. First v3 candidate after the board. |
| **Dispute voting / arbiter reputation** | Governance/economic failure modes (Sybil, vote buying, cold start) that cannot be demoed honestly in 3 minutes or tested to a verdict in 9 days. Reputation with no history is theatre. |
| **Dispute state / `RaiseDispute()`** | No on-chain effect — a dispute is an off-chain conversation that ends in the arbiter calling `Release(id)` or `Refund(id)`. A state with no effect is theatre. |
| **Creation fee / spam prevention** (fee per tab, allowlist, rate limit) | The board is open, so junk tabs cost only their creator's gas. A fee needs a recipient rule (who gets it? the deployer? burned?) and a new access-control decision — and it would make the judge's first create cost something unexplained. Accepted risk for the entry: gas per creation + newest-first ordering keeps recent real tabs visible; junk tabs are visible, not hidden. First hardening item after the hackathon, not before it. |
| **Title moderation / profanity filter** | No on-chain content policy is enforceable in 9 days without an admin — and an admin contradicts §2.1. Render escaping (§2.6) stops injection; content itself is unmoderated by design. Documented, not hidden. |
| **Partial deposits / variable price per deal** | Fixed `price` at `CreateEscrow` keeps the per-deal balance invariant to one line (I1) and removes overpayment/dust handling per deal. |
| **GRC20 support** | Native ugnot only. Token escrow adds decimals normalisation, `approve`/`transferFrom` flow, and a third-party package dependency (§3.1). A separate reference build, not a flag on this one. |
| **Arbiter bps-split (e.g. 70/30 release/refund)** | Real (live MilestoneEscrow does 0–10000 bps splits with zero-dust subtraction). It adds arithmetic to the payout path and a second `SendCoins` per resolution. V3 direction, not v2. |
| **Sweep / dust recovery for stray coins** | Anyone can bank-transfer dust to the realm (§2.7.6); a sweep needs a recipient rule (who gets it?) and a new access-control decision — and with no admin (§2.1) there is nobody to give it to. Stray dust stays locked in v2 and is visible (the realm balance exceeds the sum of `Funded` prices — I8's `≥`). Honest and visible beats a hastily-owned sweep. |
| **Pull payments** | Single payee per deal, push is correct here; pull is the v3 answer if payees multiply. Same argument as the v1 design. |
| **Upgradeability / proxy** | Impossible by platform design — realms are immutable; a new version is a new path. There is nothing to add and no admin key to protect. |
| **Pause / emergency stop** | Needs an owner/admin, which needs a key-management story — for a board with no owner, the arbiter *of each deal* is the emergency mechanism (they can refund). |
| **Realm-as-buyer composability** (another realm creating/funding tabs) | `CreateEscrow` and `Deposit` require direct EOA calls (§2.5). A realm buyer could never fund, so allowing it would strand junk tabs. Cut for v2; if a composable board is ever wanted, it needs a separate deposit path for realm buyers, not a dropped guard. |
| **Second realm, second package, auth, notifications, search** | Playbook §4: anything beyond one realm + one frontend + one happy path is scope creep. Search across the whole board would also break the bounded-read rule (I12) unless it is an off-chain indexer — which is a second product. |
| **Testnet/mainnet deploy, registration, submission, video** | Build phase only (§4.4). Testnet deploy is PM-gated after the build gates; mainnet, DoraHacks submission, and the demo video belong to the entry's submission step, not this design. |

---

## 8. Acceptance criteria — what "done" means

The build is done when **all** of these hold, verified by a fresh run
from a clean checkout following §4 exactly:

1. `gno fmt` / `gno lint` pass with zero warnings (warnings are fixed,
   not ignored); `gno test -v ./...` is green: all unit tests (§5.1,
   incl. the MsgRun regression test #16 and the cross-deal tests #17,
   #30, §5.3), all table tests (§5.2), and all sequence tests (§5.3).
2. Every panic string in §2.6 has at least one test that triggers it;
   every exported function has a success test and a rejection test.
   **Grep gate:** no retired v1 string (`escrow: ` prefix,
   `already initialized`, `not initialized yet`,
   `only the deployer can initialize`) appears in `taverntab.gno`.
3. No known bugs: the sequence-enumeration suite has been run and
   shows no handler/test function that always passes vacuously (a
   test that cannot fail tested nothing — QA spot-checks by breaking
   the realm deliberately once, e.g. flipping the `IsUserCall` check,
   and confirming test #16 goes red; and by swapping `price[id]` for
   `price[1]` in `Deposit`, and confirming test #17 goes red).
4. `gnodev` end-to-end check (§5.4) passes: fresh devnet, three keys,
   `CreateEscrow` → `Deposit(1)` → `Release(1)`, seller balance
   `+price` verified via `gnokey query bank/balances` and via the
   gnoweb board; a second tab created in the same session.
5. The frontend, against a fresh `gnodev` + fresh realm, connects
   Adena, **reads** the board (counts, open list, one deal's full
   fields), **writes** `CreateEscrow` (new tab appears), `Deposit(id)`
   (state flips to `Funded` on re-read), and `Release(id)` (tab leaves
   the open board on re-read) — verified by receipts and re-reads.
6. The happy path is demonstrable end-to-end in under 2 minutes
   (§6.4): board → create → deposit → release → seller balance
   `+price`. The gnoweb-only path (§6 fallback) works with no custom
   frontend.
7. **Nothing has been registered, submitted, or deployed to any public
   network for the hackathon** except through the PM-gated §4.4 step.
   No DoraHacks submission, no repo publication as a hackathon entry —
   those are separate PM decisions after this build.
8. `DESIGN.md` (this file) matches the shipped code: any deviation
   Backend or QA had to make is recorded here as an amendment with a
   reason, not silently diverged. In particular the §3.1 store choice
   (avl vs fallback) is recorded.

---

## 9. Open questions / [VERIFY] items

- **[VERIFY] Toolchain pin — carried, resolved in v1.** gno v1.8.1,
  `gno = "0.9"`. Do not re-pin inside this build without a recorded
  reason (§3.2).
- **[VERIFY] Deal store (`avl.Tree`) — RESOLVED 9 Dec 2026,
  amendment A11.** The primary FAILS: there is no `avl` package in
  the v1.8.1 stdlib (`gnovm/stdlibs/` lists none; `stdlibs.go`
  registers none), and the only AVL in the tree
  (`gno.land/p/nt/avl/v0`) is a `gno.land/p/...` package, which §3.1
  forbids. `gno test` from a normal directory cannot even resolve
  it (mainnet-RPC TLS failure — same mode as the v1 filetest
  blocker). Backend ships the §3.1 fallback (`map[int64]Deal` +
  append-only `[]int64` of IDs); the interface contract is unchanged
  and the unit suite (49/49) + gnodev E2E prove it.
- **[VERIFY] `CreateEscrow` return value surfacing — NEW.** Whether
  `gnokey maketx call` and the Adena `DoContract` path surface a
  crossing function's return value to the caller. The Frontend
  contract does NOT depend on it (§2.5: `NextID() - 1` after receipt
  is the contract) — this item only decides whether Frontend may use
  the return value as a fast path.
- **[VERIFY] `ListOpenIDs` qeval decoding — NEW.** The frontend's
  qeval string parser (v1 `gno.ts`) must decode the returned CSV
  string, including the empty-string case (`""`) and a 50-id page.
  Frontend confirms on the first compilable realm and records the
  exact call shape in `frontend/README.md`.
- **[VERIFY] Storage deposit per deal — RESOLVED 9 Dec 2026
  (gnodev E2E, local devnet).** The CREATOR pays, not the deployer:
  `CreateEscrow`'s total tx cost (137,100 ugnot for deal #1) was
  deducted from the creating buyer's balance, and the buyer's balance
  reconciles exactly (10¹³ − 137,100 create − 5,000 deposit fee −
  1,000,000 deposit). Measured: deal #1 — 1,321 bytes / 132,100 ugnot
  storage fee; deal #2 (same chain) — 1,003 bytes / 100,300 ugnot.
  Demo economics unchanged: tab creation is free for the deployer.
  Testnet re-check at deploy time still applies (§4.4).
- **[VERIFY] `gno test` flags / filetests — carried from v1, still
  open.** Whether `-cover`/fuzz flags exist; whether the filetest
  blocker (§5.0 (f)) has cleared on this VM. QA checks once, records
  the answer, moves on — the unit suite is the gate either way.
- **[VERIFY] Adena / gno-js-client API — carried from v1, partially
  open.** The v1 browser path is written against the SDK's published
  types but was never clicked through in a real browser (v1 open item
  3). The 3-step browser flow must be run before any demo; the Onyx
  config entry must be completed after the gated deploy (§6.2).
- **[VERIFY] Gas + storage-deposit numbers at deploy time — carried.**
  Docs say gas floor 1 ugnot / 1000 gas and storage deposit 100 ugnot
  / byte. Re-check against the live testnet at deploy time (§4.4);
  the deploy script's `-gas-fee` / `-gas-wanted` / `-max-deposit`
  values are starting points, not constants. v1's ANALYSIS.md gas
  table (Initialize 2,542,004; Deposit 2,507,270; Release 3,075,310)
  does NOT transfer to v2 — `CreateEscrow` + per-deal storage is a new
  measurement (Data Analyst).
- **[VERIFY] Hackathon prize split — carried, PM-owned.** Task brief
  says $40k pool; secondary sources split it as $10k upfront + up to
  $30k retention vs $20k total in older listings. Does not affect
  this design; PM verifies against the DoraHacks page at submission
  time.
- **PM decisions — RESOLVED (coordinator, 9 Dec 2026):** demo price
  `1000000ugnot` (= 1 GNOT) and demo tab title `"Fix my landing
  page"` CONFIRMED; Onyx seed tabs (3): (1) "Fix my landing page" 1
  GNOT, (2) "Design a logo for my café" 0.5 GNOT, (3) "Write a product
  launch post" 2 GNOT — created on the deployed realm at deploy time
  (§4.4 step 4).
- **Known limitations (not [VERIFY]s, facts):** funds can be
  permanently stuck in `Funded` if the buyer disappears and the
  arbiter never acts — there is no timeout by design (§7). Stray dust
  bank-transferred to the realm address is locked in v2 (no sweep —
  §7). The board is unmoderated and un-fee'd by design (§7): junk tabs
  cost only gas, and there is no admin to remove them. Anyone
  presenting this board as production-ready must add the timeout, the
  sweep rule, and a spam policy first.

---

## 10. Handoff notes for the other roles

- **Backend:** first do the mechanical rename (§3.1: files, package,
  `gnomod.toml`) as one commit, then resolve the §3.1 store [VERIFY]
  (avl vs fallback) and record the choice here as an amendment. Then
  write `taverntab.gno` to §2 only, TDD with QA (§5). If a line of
  code does not trace to a row in §2.5, a pattern in §2.8, or a panic
  string in §2.6, delete it or bring it back to the System Analyst.
  Resist adding a convenience function — convenience functions are
  how scope creep enters a 400-line realm. The two places to be
  paranoid: every role/price/state read must come from deal `id` in
  the same call (I9), and `openCount` must move exactly as §2.4
  specifies (I10).
- **QA:** start with §5.1 tests 1–9 (create) — they pin the ID
  allocator and the creation rule, which everything else depends on.
  Then the per-deal deposit tests (10–17) with the MsgRun regression
  test #16, then the cross-deal tests (#17, #30, §5.3) — those are the
  tests that would catch the one bug class v2 introduces. Write the
  `mustPanic`/`revive` helpers FIRST (reuse v1's) and prove they work
  by making a test red on purpose. Write the sequence tests (§5.3)
  AFTER the unit tests are green, not before. Every test starts with
  `resetState()` — now resetting `nextID`, the deals store, and
  `openCount` too. Do not patch the v1 suite; write the v2 suite.
- **Frontend:** you are unblocked on the read path as soon as
  Backend's first compilable `taverntab.gno` exists — you do not need
  the tests green to start. Verify the gnoweb-only path first (§6
  fallback), then build the app. Wire the Onyx config only after the
  gated deploy (§4.4). Amounts are `BigInt` ugnot end to end; the only
  division is the display formatting in `format.ts`. Run the 3-step
  Adena browser flow before any demo — it has never been clicked
  through in a real browser.
- **Data Analyst:** the inputs are the `gnokey` gas/storage output
  from §4 (gas wanted vs used, storage delta + fee per call), the
  filetest `// Gas:` / `// Storage:` goldens if filetests unblock,
  and the invariant/sequence test results. New questions in v2:
  `CreateEscrow` gas + per-deal storage cost (ugnot), `ListOpenIDs`
  gas vs page size and vs board size (does the MAX_SCAN bound show up
  in the numbers?), and whether `openCount`'s extra storage write is
  measurable. The v1 gas table does not transfer — re-measure.
- **PM:** the open decisions are the demo price + title (§9), the
  Onyx seed tabs (§4.4 step 4, §9), and the testnet-deploy gate
  (§4.4 — NOT in this build step). Everything else in this doc is
  final unless a role finds a contradiction — in which case the
  contradiction comes back here, not into the code. Suggested build
  order for the 9 days (PM owns the schedule): Day 1–2 Backend store
  + `CreateEscrow` + QA create tests; Day 3–4 per-deal
  Deposit/Release/Refund + cross-deal tests; Day 5 listing + Render +
  Frontend board; Day 6 gnodev E2E + Adena browser flow; Day 7 Onyx
  deploy (gated) + seed tabs; Day 8 freeze + demo video; Day 9 buffer
  + submit ≥30 min early. No new features after Day 6.

---

## 11. Amendment log (v1 → v2 — what changed, and the two open items)

| # | Change | Reason |
|---|---|---|
| A1 | Entry renamed "Tavern Escrow" → **"Tavern Tab"**; package `escrow` → `taverntab`; module `gno.land/r/dev/escrow` → `gno.land/r/dev/taverntab`; files renamed (§3.1). | Coordinator decision D1 (9 Dec 2026 07:53 WIB): a live Onyx realm named TavernEscrow already exists; same-name shipping risks a creativity hit and judge confusion. |
| A2 | Panic prefix `escrow: ` → `tavern: ` (all messages). | Matches the entry name; avoids confusion with the existing TavernEscrow realm. Low cost: QA rewrites panic assertions anyway (every function gains `id`). |
| A3 | `Initialize()` + realm-level state/roles/price/`totalPaid` removed; `CreateEscrow` added; all money functions gain `id`; per-deal getters replace global getters. | The extension (§1): one realm, many tabs. Globals are the cross-deal leakage vector — they had to go, not just be supplemented. |
| A4 | Invariants I1–I6 restated per deal; new invariants I7–I12 (§2.9). | The registry's new properties (IDs, aggregate conservation, isolation, open-set consistency, creation integrity, bounded discovery) need names, or QA cannot test them. |
| A5 | `ListOpenIDs` + `OpenCount` + `openCount` counter + MAX_SCAN bound added (§2.4–2.5). | Discovery is the extension's product surface; unbounded reads are its DoS vector. |
| A6 | `Render` routes on `path` (board home + `deal/<id>`), caps at 20 open tabs, escapes titles (§2.6). | The board must be browsable on gnoweb with no frontend; titles are attacker-controlled input. |
| A7 | `CreateEscrow` requires `IsUserCall()` (§2.5). | A realm buyer could never fund (Deposit requires an EOA) — uniform "every buyer is a direct wallet caller" rule, no stranded tabs. |
| A8 | **Open item (1) RESOLVED — dead panic string dropped.** `escrow: not initialized yet` removed from the §2.6 catalogue (with `escrow: already initialized` and `escrow: only the deployer can initialize`, both retired with `Initialize`). The state-before-role fix had already made the string redundant — pre-`Initialize` calls reported `invalid state (want Created, have Uninitialized)` — and v2 has no `Uninitialized` state at all. §5.4's coverage gate is satisfiable again. | Reference build log open item 1 (grep-confirmed dead string, test header item (e)). |
| A9 | **Open item (2) RESOLVED — stale test-header comment.** `escrow_test.gno` header [VERIFY] item (b) ("OPEN", tests "LEFT FAILING") updated to RESOLVED: the state-before-role decision was made and the fix landed 2026-12-09; all 28 v1 tests pass (PM re-ran twice). Header item (e) updated to RESOLVED per A8. The v1 tests themselves are superseded by the §5 v2 suite, not patched. | Reference build log open item 2 (comment contradicted the green suite). |
| A10 | Demo flow extended to create → fund → settle, all in the UI (§6.4); Frontend scope grows from one write to three writes (§6). | The v1 single-write scope cannot demo a board. The three writes share one call shape; the scope growth is one form + two buttons, not a second product. |
| A11 | **Store choice — fallback ships.** The §3.1 primary (`avl.Tree` as Gno stdlib) FAILED its [VERIFY]: no `avl` package exists in the v1.8.1 stdlib (`gnovm/stdlibs/` lists bufio/bytes/chain/crypto/encoding/errors/hash/html/io/math/net/path/regexp/sort/strconv/strings/sys/time/unicode — no `avl`; `stdlibs.go` registers none), and the only AVL in the tree is `gno.land/p/nt/avl/v0`, a `gno.land/p/...` package §3.1 forbids. `gno test` from a normal directory cannot resolve it (mainnet-RPC TLS failure — same mode as the v1 filetest blocker); it only loads from inside the gno checkout. Backend (probe in the checkout: `TestAvlRoundTrip` PASS) and QA (stdlib audit) independently reached the same conclusion. **Shipped store: `map[int64]Deal` + append-only `[]int64` (`dealIDs`) in creation order.** Observable behaviour is identical (dense IDs from 1 make the slice the ordered index; `ListOpenIDs` scans downward bounded by MAX_SCAN). No `gno.land/p/...` imports in the shipped realm; §3.1 and §9 updated. | §3.1 [VERIFY] + §9 store item (both now RESOLVED). QA test header [VERIFY] (h). |
| A12 | **`nextID` starts at 1, not 0.** §2.2/§2.4 said the var "starts 0", but §2.5 says `CreateEscrow` "assigns `id = nextID` then `nextID++` (first deal: id 1)", §5.1 #1 requires `NextID()==1` on a fresh board, and I7 requires `DealCount()==nextID-1`. Those four hold together only if the var starts at 1. **Resolution: `nextID` is the next ID to assign; `init` sets `nextID = 1`; `DealCount() == nextID - 1`; `NextID() == nextID`; `CreateEscrow` does `id = nextID; nextID++`.** Internal var names pinned by the QA suite: `deals` / `dealIDs` / `nextID` / `openCount` / `deployer`. §2.2/§2.4 body text corrected. | Coordinator steer 9 Dec 2026 08:07 WIB (QA suite assumes `nextID = 1` in `resetState`); QA test header [VERIFY] (i) now RESOLVED. |
| A13 | **`init` does three things, not one.** §2.2 said `init` "does exactly one thing: record deployer". The shipped `init` also sets `nextID = 1` (A12) and creates the `deals` map — a nil map would panic on the first `CreateEscrow` assignment. Every other var stays at its zero value. | Implementation necessity, found in TDD (first `CreateEscrow` on a nil map panics). |
| A14 | **Title length is BYTES, not chars.** §2.5/§2.4 said "1–80 chars"; Gno `len(string)` counts bytes. The realm enforces `len(title)` 1–80 bytes; the QA suite tests ASCII boundaries only (0/1/80/81) and does not pin multibyte behaviour. A non-ASCII title of ≤80 bytes passes; one of 81+ bytes is rejected even if it has fewer than 80 runes. The frontend's client-side length check (§6.1) must count bytes the same way. | QA test header [VERIFY] (k) now RESOLVED. |
| A15 | **Payout success tests (§5.1 #18/#19/#25/#30) are E2E-only, not unit tests.** A successful `Release`/`Refund` must SendCoins(price) with an empty OriginSend, but in `gno test` the crossing call's banker holds only that call's OriginSend, so SendCoins panics with a native Go panic (`source address ... has; cannot send ...ugnot`) that `revive` cannot catch — it crashes the test binary (v1-proven, 7 probes, carried to v2 unchanged on v1.8.1). QA omits #18/#19/#25/#30 from the unit suite (recorded as D-QA1 in the test header) and covers the guard halves via `forceTerminal` (D-QA2/D-QA3/D-QA4). **The balance half (I4) and the terminal transitions (I2) are proven ONLY by the gnodev E2E (§5.4) and the testnet smoke** — both now green (Chain A: seller +1,000,000 exactly; Chain B: buyer +1,000,000 exactly). §8.1's "#30" is therefore satisfied by the §5.4 E2E, not by a unit test. | QA test header D-QA1; Backend probe finding 9 Dec 2026. |

---

## Sources (Gno-specific; EVM sources live in `security.md` / `testing.md`)

- Gno.land docs — Getting started (toolchain, `gnodev`, `gnokey`,
  networks, gas/storage fees): https://docs.gno.land/builders/getting-started/
- Gno.land docs — Working with realms (realm vs package, `unsafe`
  caller APIs): https://docs.gno.land/resources/realms/
- Gno.land docs — Understanding Gno Packages (import rules, paths):
  https://docs.gno.land/resources/gno-packages/
- Gno.land docs — Running & Testing Gno code (`gno test`, filetests,
  directives): https://docs.gno.land/resources/gno-testing/
- Gno.land docs — Effective Gno (global vars, `panic`, `init()`,
  `IsUserCall()` vs `IsUser()` MsgRun trap):
  https://docs.gno.land/resources/effective-gno/
- Gno.land docs — Interrealm Specification v2 (crossing, contexts,
  panic/recover across boundaries):
  https://docs.gno.land/resources/gno-interrealm-v2/
- Gno.land docs — RPC clients (`gno-js-client`, `gnoclient`,
  `vm/qeval` JSON endpoints):
  https://docs.gno.land/builders/rpc-clients/
- Gno.land docs — Gno Security Guide for Realm Authors (write-authority
  laundering, caller identity, Render sanitisation):
  https://docs.gno.land/resources/gno-security-guide/
- Gno.land docs — Gno Contract Review Guide for AI Agents (11 checks):
  https://docs.gno.land/resources/gno-ai-contract-review/
- Live testnet realms consulted as implementation evidence (Onyx,
  `onyx.testnets.gno.land`, public `$source` pages): `escrowv2`
  (multi-milestone escrow — exact-envelope + direct-wallet patterns),
  `kolektif` (`requireExact`, `IsUserCall` guard, `SendCoins` shape),
  `ward` (vault deposit guard, `testing.IssueCoins`/`SetOriginSend`
  harness), `arisan` (old-`std` → v1.8.0 `chain`-family port table),
  `oracle` (revive-vs-recover test harness split), `registry`
  (`init` records deployer via `OriginCaller`, `BankerTypeRealmSend`
  payouts + refunds), `b05` (B05 MsgRun training ground),
  `tavernpay` (recurring mandates; binary-install GNOROOT quirk note),
  `survivor2` (`gno test` outside a gno checkout quirk; Onyx deploy
  flags), `yulecircle` (address-namespace deploy + `gpas` verdict
  check), `demo_grc20` (GRC20 canonical pattern; no-`std`-in-v1.8.0
  note), `MilestoneEscrow` (CEI payouts + bps splits, dev.to
  write-up — the v2 direction for §7, cut here), `boards`
  (`gno.land/r/demo/boards` — ordered-post store pattern for §3.1).
- Gnome Tavern Hackathon terms (prize split, deadline, judging
  weights, no-"Gno"-prefix rule): task brief + coordinator decision
  D1 (9 Dec 2026 07:53 WIB — rename to "Tavern Tab" after the live
  TavernEscrow collision was verified) + secondary summaries at
  https://devgrantsdaily.com/items/2026-12-03-gnome-tavern-hackathon-gno-land-2026/
  (prize-split disagreement flagged [VERIFY] in §9; DoraHacks page is
  authoritative at submission time).
- Prior design superseded here: `DESIGN.md` v1 ("Tavern Escrow",
  1,078 lines, validated 28/28 `gno test` PASS 2026-12-09) and
  `../reference-escrow/DESIGN.md` (Solidity reference it translated).
  The reference build (v1 code + tests + BUILD-LOG.md + ANALYSIS.md)
  is preserved untouched in
  `~/workspace/bounty-hunters/web3-knowledge/reference-gno-realm/`.
