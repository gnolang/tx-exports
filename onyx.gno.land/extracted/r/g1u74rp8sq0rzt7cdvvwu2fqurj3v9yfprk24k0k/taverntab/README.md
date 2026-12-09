# Tavern Tab — realm README (Backend)

> **Rename (D1, 9 Dec 2026):** entry renamed "Tavern Escrow" → "Tavern Tab"; package `escrow` → `taverntab`; panic prefix `escrow: ` → `tavern: ` (DESIGN v2 §1.6). Historical sections below (§ Verified results, Fix 2026-12-09, full command logs, Test report) record the 2026-12-09 reference build under the old name — behavior is unchanged, only names changed. The dev realm address for the renamed path is re-derived in the Phase 1 gnodev dry-run (see TOOLCHAIN.md).

Minimal three-party escrow realm (buyer / seller / arbiter): `Deposit` /
`Release` / `Refund`, one fixed-price deal in ugnot. Learning/proof build —
**local + testnet validation only. Do NOT register, submit, or deploy
anything for the hackathon from this repo.** Testnet deploy is PM-gated
(DESIGN.md §4.4).

Spec: `DESIGN.md`. Toolchain notes + [VERIFY] resolutions:
`TOOLCHAIN.md`.

## Toolchain (pinned)

- `gno` / `gnokey` / `gnodev` / `gnoweb` **v1.8.1**, `gno = "0.9"`.
- Install: official script `--version v1.8.1`, then
  `git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno.git ~/.gno/src`
  and `export GNOROOT="$HOME/.gno/src"` — the binary install ships no
  stdlib and its baked GNOROOT (`/__w/gno/gno`) does not exist on this VM.
  Full steps in `TOOLCHAIN.md`.

Every command below assumes:

```bash
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"
```

## Realm

- Package: `taverntab`; local path: `gno.land/r/dev/taverntab`
- Local devnet realm address (derived from the path; seen in tx events):
  `g1tap3n0j9trlmc0ty67ws5azjtf72dr5eg36cvm` — re-derived 9 Dec 2026
  (v2); the old `g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5` belonged to
  the retired `gno.land/r/dev/escrow` path and is stale.
- Demo price: `1000000ugnot` (= 1 GNOT); demo tab: `"Fix my landing page"`
- Store: `map[int64]Deal` + append-only `[]int64` (`dealIDs`) — DESIGN
  amendment A11 (the `avl.Tree` primary failed its [VERIFY]: no `avl`
  in the v1.8.1 stdlib). No `Initialize()` — the board is live at
  addpkg; `init` records the deployer, sets `nextID = 1`, creates the
  deals map (amendments A12/A13).

## Check + test

```bash
gno fmt ./...
gno lint ./...
gno test -v ./...   # unit suite (QA, v2): 49/49 PASS, 9 Dec 2026
                    # (see "Tavern Tab v2 — verified results" below).
                    # Filetests remain blocked on v1.8.1 (mainnet-RPC
                    # setup failure — see TOOLCHAIN.md); the gnodev E2E
                    # below is the backstop, per DESIGN §5.4.
```

## Local run (gnodev) — verified end-to-end 2026-12-09

Terminal A:

```bash
gnodev .   # chain id dev, RPC http://localhost:26657, gnoweb http://localhost:8888
```

gnodev prefunds every key in the gnokey keybase at startup (10¹³ ugnot
each). **Add keys before starting gnodev**, or restart it after adding
them. Keys used for the verified run (local devnet only):

| key | address |
|---|---|
| `buyer` | `g1ne59ukus4hh487ucuu85klprsrmlyml68u26s3` |
| `seller` | `g1ve2y4fm2wtld0kqgszhkyr4catdx7xaxwpnl7l` |
| `arbiter` | `g1z98tcwnedptdl8zss954t75c0cref8jdz5xp5y` |
| `deployer` | `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` (gnodev default creator; the address `init` records — see TOOLCHAIN.md for recovery) |

> **Key status, 2026-12-09 (post-fix E2E):** the four keys above can no
> longer sign — their passphrase was never recorded and is not
> recoverable from the keybase (six obvious defaults tried, all
> rejected). They are orphaned. The post-fix E2E below uses the `e2e-*`
> keys (same deployer address, recovered from the public test seed)
> with the dev-only passphrase recorded in the new section. Use the
> `e2e-*` keys for all future local runs.

Terminal B — **working gas values** (measured on gnodev, v2 realm,
9 Dec 2026; `-gas-wanted 5000000 -gas-fee 5000ugnot` throughout).
No `Initialize` in v2 — the board is live at addpkg. Sign
non-interactively with
`printf '%s\n' "tavern-escrow-dev" | gnokey maketx ... --insecure-password-stdin`
(dev-only passphrase for the `e2e-*` keys; local devnet only):

```bash
R=http://localhost:26657
# Create tab #1 (buyer creates; returns id 1; no coins attached):
printf '%s\n' "tavern-escrow-dev" | gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "CreateEscrow" \
  -args "g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc" \
  -args "g1snx92kfkzcmnsv6g7pn7ax0khjyxt5fmawthdf" -args "1000000" -args "Fix my landing page" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote $R --insecure-password-stdin e2e-buyer

# Fund it (buyer, exact price):
printf '%s\n' "tavern-escrow-dev" | gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Deposit" \
  -args "1" -send "1000000ugnot" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote $R --insecure-password-stdin e2e-buyer

# Settle it (buyer or arbiter):
printf '%s\n' "tavern-escrow-dev" | gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Release" \
  -args "1" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote $R --insecure-password-stdin e2e-buyer
#  ... or Refund (arbiter only) instead of Release, on a fresh chain:
printf '%s\n' "tavern-escrow-dev" | gnokey maketx call -pkgpath "gno.land/r/dev/taverntab" -func "Refund" \
  -args "1" \
  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid dev -remote $R --insecure-password-stdin e2e-arbiter
```

Reads (no wallet, no tx):

```bash
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.DealCount()" -remote $R
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.NextID()" -remote $R
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.OpenCount()" -remote $R
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.ListOpenIDs(0, 10)" -remote $R
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.DealStateName(1)" -remote $R
gnokey query vm/qeval --data "gno.land/r/dev/taverntab.Render(\"\")" -remote $R
gnokey query bank/balances/<g1-address> -remote $R
# or open http://localhost:8888/r/dev/taverntab (board home) and
# http://localhost:8888/r/dev/taverntab:deal/1 (tab detail — note the
# COLON: gnoweb passes Render args after ":", a "/deal/1" path 404s
# because gnoweb resolves it as a package path).
```
# or open http://localhost:8888/r/dev/taverntab (Render + Actions tab)
```

## Tavern Tab v2 — verified results (gnodev, 2026-12-09)

Realm `gno.land/r/dev/taverntab`, address
`g1tap3n0j9trlmc0ty67ws5azjtf72dr5eg36cvm`, gno v1.8.1. Three fresh
chains (Chain A twice — once pre-fix, once after the Render price
fix — plus Chain B). Keys: `e2e-buyer` / `e2e-seller` / `e2e-arbiter`
(passphrase `tavern-escrow-dev`, dev-only). All balances start at
10,000,000,000,000 ugnot (gnodev prefund).

### Unit tests — 49/49 PASS

`gno test -v .`: 49 `--- PASS`, 0 FAIL, ~49s. `gno fmt -diff` clean,
`gno lint` clean. One QA test bug found and fixed by Backend during
the green run: `TestListOpenIDsNewestFirst` deposited deal #2 but
called `forceTerminal` on deal #1, which requires the deal to be
Funded first — the deposit target is now #1 (test-only fix; the
realm needed no change). The payout success tests (§5.1 #18/#19/
#25/#30) are E2E-only by design (DESIGN amendment A15): a successful
payout cannot execute in `gno test` on v1.8.1.

### Chain A — Release path + stray dust (fresh chain, fixed realm)

| Check | Result | Observed |
|---|---|---|
| Fresh board | PASS | `DealCount()` 0, `NextID()` 1, `OpenCount()` 0, `ListOpenIDs` `""`; `Deployer()` = `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` (init records the deployer) |
| CreateEscrow #1 ("Fix my landing page", 1,000,000) | PASS | GAS 3,110,916; STORAGE 1,321 bytes / 132,100 ugnot; `EscrowCreated` event (id 1, buyer/seller/arbiter/price/title); DealCount 1, NextID 2, OpenCount 1, state `Created`, `ListOpenIDs` `"1"` |
| Wrong-amount Deposit (999,999) | PASS | rejected `tavern: deposit requires exactly 1000000 ugnot`; state stays `Created` |
| Exact Deposit (1,000,000) | PASS | GAS 2,826,656; `Deposited` event; state `Funded`; `TotalPaid` 0; seller unchanged |
| Stray dust (12,345 bank-sent to realm) | PASS | realm 1,012,345; state stays `Funded`, `TotalPaid` 0 (I1-stray) |
| Release (buyer) | PASS | GAS 2,995,224; `Released` event; seller 10,000,000,000,000 → 10,000,001,000,000 (+1,000,000 exactly); realm retains exactly 12,345; state `Released`, `TotalPaid` 1,000,000, OpenCount 0, `ListOpenIDs` `""` |
| Double-Release / Refund-after-Release | PASS | both rejected `tavern: invalid state (want Funded, have Released)`; state + realm unchanged |
| Second deal in same session ("Design a logo for my café", 500,000) | PASS | GAS 3,268,460; STORAGE 1,003 bytes / 100,300 ugnot; `EscrowCreated` id 2; DealCount 2, NextID 3, OpenCount 1, `ListOpenIDs` `"2"`; deal #1 still `Released`, #2 `Created` |
| gnoweb board | PASS | `http://localhost:8888/r/dev/taverntab` (HTTP 200) shows "Tavern Tab", DealCount 2, OpenCount 1, deal #2 only — the released deal is gone from the open list |
| gnoweb detail | PASS | `http://localhost:8888/r/dev/taverntab:deal/1` (colon form) shows title, `Released`, `Total paid: 1000000 ugnot` |

### Chain B — Refund path (fresh chain)

| Check | Result | Observed |
|---|---|---|
| CreateEscrow → Deposit | PASS | GAS 3,110,916 / 2,826,656; state `Funded`; realm 1,000,000 |
| Refund (arbiter) | PASS | GAS 2,994,990; `Refunded` event; realm → buyer exactly 1,000,000 (buyer 9,999,998,857,900 → 9,999,999,857,900); seller unchanged; realm empty; state `Refunded`, `TotalPaid` 1,000,000, OpenCount 0 |
| Double-Refund / Release-after-Refund | PASS | both rejected (Error, empty TX HASH); state stays `Refunded`, buyer/realm unchanged — the exact strings (`tavern: invalid state (want Funded, have Refunded)`) are pinned by the unit suite (`TestRefundRejectsTwice`, `TestReleaseRejectsAfterRefund`) |
| gnoweb board | PASS | DealCount 1, OpenCount 0; the refunded deal is gone from the open list |

### Gas table (v2, local devnet, fixed realm — Data Analyst input)

| Function | Gas used | Storage |
|---|---|---|
| CreateEscrow #1 (first deal on a fresh board) | 3,110,916 | 1,321 bytes / 132,100 ugnot |
| CreateEscrow #2 (second deal, same chain) | 3,268,460 | 1,003 bytes / 100,300 ugnot |
| Deposit | 2,826,656 | no storage-delta line reported |
| Release | 2,995,224 | no storage-delta line reported |
| Refund | 2,994,990 | no storage-delta line reported |
| ListOpenIDs | — (read-only qeval, no gas charged) | — |

Notes: the creator pays the storage deposit, not the deployer
(buyer balance reconciles exactly: 10¹³ − 137,100 create −
5,000 deposit fee − 1,000,000 deposit — DESIGN §9 storage-deposit
[VERIFY] resolved). The Render price-format fix cost ~7,770 gas per
crossing call (pre-fix realm: CreateEscrow 3,103,146 / Deposit
2,818,886 / Release 2,987,454 — the larger package costs more to
load). Rejected txs still consume gas (wrong-amount Deposit
2,271,599; double-Release 1,514,995). v1 gas numbers do NOT transfer
to v2. Testnet re-measurement at deploy time still applies.

### Render price-format fix (found by this E2E, fixed same day)

The first Chain A run showed the board rendering
`0 GNOT (500000 ugnot) + 500000 ugnot remainder` — the amount twice.
`priceStr` now renders integer GNOT plus remainder ugnot, once:
`1 GNOT` for 1,000,000; `0 GNOT + 500000 ugnot` for 500,000 (DESIGN
§2.6). Locked by a new probe test (`TestRenderPriceFormat`); the QA
suite still passes 49/49 after the fix, and Chain A was re-run in
full on a fresh chain with the fixed realm.

## Verified results — v1 (gnodev, 2026-12-09)

Release path (fresh chain): Initialize → `Initialized` event, state
`Created`, price 1,000,000 → wrong-amount Deposit (999,999) rejected
with `escrow: deposit requires exactly 1000000 ugnot`, state stays
`Created` → exact Deposit → `Deposited` event, coins buyer → realm,
state `Funded` → Release (buyer) → `Released` event, realm → seller
exactly 1,000,000 ugnot (seller 10,000,000,000,000 →
10,000,001,000,000), state `Released`, `TotalPaid()` 1,000,000 →
second Release rejected with
`escrow: invalid state (want Funded, have Released)`.

Refund path (fresh chain): Initialize → Deposit → Refund (arbiter) →
`Refunded` event, realm → buyer exactly 1,000,000 ugnot (buyer balance
reconciles to the deposit + gas fee), state `Refunded`, `TotalPaid()`
1,000,000 → Release after Refund rejected with
`escrow: invalid state (want Funded, have Refunded)`.

B05 check (fresh chain): a `gnokey maketx run` script calling
`Deposit` with `-send 1000000ugnot` as the buyer was rejected with
`escrow: deposit must be a direct wallet call`; state stayed `Created`,
no coins credited. The `IsUserCall()` guard works on a real chain.

`init` check: `Deployer()` returns gnodev's default creator address on
every fresh chain, proving `unsafe.OriginCaller()` in `init` records
the deployer.

## Fix 2026-12-09 — state-before-role + full green suite + §5.4 E2E (post-fix)

### The fix (Backend, option (a) — implementation matches DESIGN §5.1 #12)

QA gate was FAIL 26/28: `TestDepositRejectsBeforeInitialize` and
`TestCallsRejectBeforeInitialize` expected pre-`Initialize` calls to panic
`escrow: invalid state`, but the realm checked the role first and the roles
are empty pre-`Initialize`, so it panicked with the role message instead.
The calls were still safely rejected (I3/I5 held) — spec-vs-implementation
mismatch, not a safety bug.

Change in `escrow.gno` only (no other behaviour, error string, or funds
logic touched; `escrow_test.gno` untouched):

- `Deposit` (~line 108): state check moved before the role check. Order is
  now `IsUserCall` guard -> state (`Created`) -> buyer role -> envelope.
  The `IsUserCall` guard stays first: it is a payment-envelope guard, not
  a role check (the B05 MsgRun test still expects its message in `Created`).
- `Release` (~line 132): state check moved before the role check. Order is
  now no-payment guard -> state (`Funded`) -> buyer-or-arbiter role -> CEI
  payout. The no-payment guard stays first: envelope guard, not a role check.
- `Refund` (~line 157): same reorder — no-payment guard -> state (`Funded`)
  -> arbiter role -> CEI payout.
- Each function carries a comment recording the reorder and why.

### Unit tests — 28/28 green

```
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"
gno test -v .   # gno version: v1.8.1, 17.5s, 0 build errors
# --- PASS: all 28 tests, including the two previously failing
# TestDepositRejectsBeforeInitialize and TestCallsRejectBeforeInitialize
ok      .       17.48s
```

### E2E keys (local devnet only — play ugnot, no real funds)

The original `buyer`/`seller`/`arbiter`/`deployer` keys are orphaned (see
note in the Local run section): their passphrase was never recorded.
Recovery, 2026-12-09:

- `e2e-deployer` = the same deployer address
  `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5`, re-imported with
  `gnokey add e2e-deployer --recover --force` from the public test seed
  (TOOLCHAIN.md) — so `Initialize` (deployer-only) still works.
- `e2e-buyer` / `e2e-seller` / `e2e-arbiter` = fresh keys, created with
  `gnokey add <name>`.

| key | address |
|---|---|
| `e2e-buyer` | `g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf` |
| `e2e-seller` | `g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc` |
| `e2e-arbiter` | `g1snx92kfkzcmnsv6g7pn7ax0khjyxt5fmawthdf` |
| `e2e-deployer` | `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` |

Dev-only passphrase for all four `e2e-*` keys: `tavern-escrow-dev`.
Sign non-interactively with
`printf '%s\n' "tavern-escrow-dev" | gnokey maketx ... --insecure-password-stdin`.
**Local devnet only — never use these keys or this passphrase anywhere else.**
gnodev prefunds every key in the keybase at startup (10^13 ugnot each), so
add keys BEFORE starting gnodev, and restart it after adding any key.

Run-book note: after starting `gnodev .`, do NOT trust the RPC `/status`
endpoint as "ready" — it answers while `abci_query` still returns 502
(proxy not up yet). Wait until a `gnokey query vm/qeval` succeeds before
running any transaction (a first Chain B attempt failed exactly this way:
every call 502'd, and only the last call reached the VM once the node was
up — that stray call is itself evidence the fix works live: pre-`Initialize`
`Release` panicked `escrow: invalid state (want Funded, have Uninitialized)`
instead of the old role message).

### Verified results (gnodev, 2026-12-09, post-fix — two fresh chains)

Price 1,000,000 ugnot (= 1 GNOT) on both chains. Realm address
`g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5`.

| Check | Result | Observed |
|---|---|---|
| Chain A: Initialize → Deposit → Release, seller +price | PASS | seller 10,000,000,000,000 → 10,000,001,000,000 (+1,000,000 exactly); state `Released`; `TotalPaid()` 1,000,000 |
| Chain A: stray-dust retention after Release (I1-stray) | PASS | 12,345 ugnot bank-sent to realm pre-Release; realm 1,012,345 → after Release exactly 12,345 retained; state stayed `Funded` and `totalPaid` 0 while the dust sat there |
| Chain A: double-Release rejected (I2-terminal) | PASS | `escrow: invalid state (want Funded, have Released)`; state stays `Released`, realm stays 12,345 |
| Chain A: Refund-after-Release rejected (I2-terminal) | PASS | `escrow: invalid state (want Funded, have Released)`; state stays `Released`, `totalPaid` stays 1,000,000, realm stays 12,345 |
| Chain A: events | PASS | `Initialized` (buyer/seller/arbiter/price), `Deposited` (buyer/amount), `Released` (seller/amount) — all with DESIGN §2.6 keys/values |
| Chain B: Initialize → Deposit → Refund, buyer +price (I4) | PASS | realm → buyer exactly 1,000,000; buyer 9,999,998,995,000 → 9,999,999,995,000; seller unchanged 10,000,000,000,000; realm empty; state `Refunded`; `TotalPaid()` 1,000,000 |
| Chain B: double-Refund rejected (I2-terminal) | PASS | `escrow: invalid state (want Funded, have Refunded)`; state stays `Refunded`, `totalPaid` stays 1,000,000, realm empty |
| Chain B: Release-after-Refund rejected (I2-terminal) | PASS | `escrow: invalid state (want Funded, have Refunded)`; state stays `Refunded`, buyer/realm unchanged |
| Chain B: events | PASS | `Initialized`, `Deposited`, `Refunded` (buyer/amount) — DESIGN §2.6 keys/values |
| `init` deployer-recording (both chains) | PASS | `Deployer()` returns `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5` on every fresh chain |
| Buyer balance reconciliation (Chain A) | PASS | buyer 10,000,000,000,000 → 9,999,998,972,155 = −1,000,000 deposit −12,345 stray −3×5,000 gas fees −500 Release storage fee |

This closes the §5.4 backstop for I1-stray, I2-terminal, I4, and Events —
the coverage unit tests cannot provide on v1.8.1 (see `escrow_test.gno`
header). No registration, submission, or deployment was made for the
hackathon; local devnet only.

### Full command log — Chain A (Release path + stray dust)

```
=== A0 baseline balances ===
seller before: height: 0 data: "10000000000000ugnot" 
buyer  before: height: 0 data: "10000000000000ugnot" 
realm  before: height: 0 data: "" 
Deployer(): height: 0
data: ("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5" .uverse.address)
StateName() before Initialize: height: 0
data: ("Uninitialized" string)
=== A1 Initialize (e2e-deployer) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   2542004
HEIGHT:     3
STORAGE DELTA:  217 bytes
STORAGE FEE:    21700ugnot
TOTAL TX COST:  26700ugnot
EVENTS:     [{"type":"Initialized","attrs":[{"key":"buyer","value":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf"},{"key":"seller","value":"g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc"},{"key":"arbiter","value":"g1snx92kfkzcmnsv6g7pn7ax0khjyxt5fmawthdf"},{"key":"price","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"},{"bytes_delta":217,"fee_delta":{"denom":"ugnot","amount":21700},"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    8tvNyQ1O6AhTxHNu3hlGL11KD1YtgYWNx0YOZ++CejI=
StateName() after Initialize: height: 0
data: ("Created" string)
Price(): height: 0
data: (1000000 int64)
=== A2 Deposit exact price (e2e-buyer) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   2507270
HEIGHT:     5
EVENTS:     [{"from":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf","to":"g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5","coins":[{"denom":"ugnot","amount":1000000}]},{"type":"Deposited","attrs":[{"key":"buyer","value":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf"},{"key":"amount","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    4eghDC4iDlOkIpLBVhIa7EaKHNzOFcLbZYfCly9kxYI=
StateName() after Deposit: height: 0
data: ("Funded" string)
realm balance after Deposit: height: 0 data: "1000000ugnot" 
=== A3 stray transfer: buyer sends 12345ugnot straight to realm ===
Enter password.

OK!
GAS WANTED: 5000000
GAS USED:   932617
HEIGHT:     7
EVENTS:     [{"from":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf","to":"g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5","coins":[{"denom":"ugnot","amount":12345}]}]
INFO:       
TX HASH:    7nZvJjn22ofI3OrB/KPOrrGUcqDbd0jPWHloAenjMYc=
realm balance after stray (expect 1000000+12345 = 1012345): height: 0 data: "1012345ugnot" 
StateName() after stray (expect Funded): height: 0
data: ("Funded" string)
TotalPaid() after stray (expect 0): height: 0
data: (0 int64)
=== A4 Release (e2e-buyer) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   3075310
HEIGHT:     9
STORAGE DELTA:  5 bytes
STORAGE FEE:    500ugnot
TOTAL TX COST:  5500ugnot
EVENTS:     [{"from":"g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5","to":"g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc","coins":[{"denom":"ugnot","amount":1000000}]},{"type":"Released","attrs":[{"key":"seller","value":"g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc"},{"key":"amount","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"},{"bytes_delta":5,"fee_delta":{"denom":"ugnot","amount":500},"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    v9kI8xhIVBwR47ZtYaecedP1Je3oZ2qH+FURJ3YG7uI=
StateName() after Release: height: 0
data: ("Released" string)
TotalPaid() after Release: height: 0
data: (1000000 int64)
seller after (expect +1000000 vs A0): height: 0 data: "10000001000000ugnot" 
realm after Release (expect exactly 12345 stray retained): height: 0 data: "12345ugnot" 
buyer after Release: height: 0 data: "9999998972155ugnot" 
=== A5 double Release (e2e-buyer) — expect rejection ===
Enter password.
GAS WANTED: 5000000
GAS USED:   1242254
HEIGHT:     0
EVENTS:     []
INFO:       vm.version=v1.8.1, suggested gas-wanted (gas used + 5%): 1304367
TX HASH:    
--= Error =--
Data: escrow: invalid state (want Funded, have Released)
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - deliver transaction failed: log:msg:0,success:false,log:--= Error =--
Data: errors.FmtError{format:"escrow: invalid state (want Funded, have Released)", args:[]interface {}(nil)}
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - VM panic: escrow: invalid state (want Funded, have Released)
Stacktrace:
panic: escrow: invalid state (want Funded, have Released)
Release at gno.land/r/dev/escrow/escrow.gno:142


Stack Trace:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:88
    1  /__w/gno/gno/tm2/pkg/errors/errors.go:103
    2  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1567
    3  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1521
    4  /__t/go/1.25.9/x64/src/runtime/panic.go:783
    5  /__w/gno/gno/gnovm/pkg/gnolang/machine.go:1891
... 28 more lines elided,events:[]
--= /Error =--

StateName() after double-Release attempt: height: 0
data: ("Released" string)
realm balance after double-Release attempt: height: 0 data: "12345ugnot" 
=== A6 Refund after Release (e2e-arbiter) — expect rejection ===
Enter password.
GAS WANTED: 5000000
GAS USED:   1241170
HEIGHT:     0
EVENTS:     []
INFO:       vm.version=v1.8.1, suggested gas-wanted (gas used + 5%): 1303229
TX HASH:    
--= Error =--
Data: escrow: invalid state (want Funded, have Released)
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - deliver transaction failed: log:msg:0,success:false,log:--= Error =--
Data: errors.FmtError{format:"escrow: invalid state (want Funded, have Released)", args:[]interface {}(nil)}
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - VM panic: escrow: invalid state (want Funded, have Released)
Stacktrace:
panic: escrow: invalid state (want Funded, have Released)
Refund at gno.land/r/dev/escrow/escrow.gno:167


Stack Trace:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:88
    1  /__w/gno/gno/tm2/pkg/errors/errors.go:103
    2  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1567
    3  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1521
    4  /__t/go/1.25.9/x64/src/runtime/panic.go:783
    5  /__w/gno/gno/gnovm/pkg/gnolang/machine.go:1891
... 28 more lines elided,events:[]
--= /Error =--

StateName() after Refund-after-Release attempt: height: 0
data: ("Released" string)
TotalPaid() after Refund-after-Release attempt: height: 0
data: (1000000 int64)
realm balance after Refund-after-Release attempt: height: 0 data: "12345ugnot" 
=== END CHAIN A ===
```

### Full command log — Chain B (Refund path)

```
=== B0 baseline balances ===
buyer  before: height: 0 data: "10000000000000ugnot" 
seller before: height: 0 data: "10000000000000ugnot" 
realm  before: height: 0 data: "" 
Deployer(): height: 0
data: ("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5" .uverse.address)
StateName() before Initialize: height: 0
data: ("Uninitialized" string)
=== B1 Initialize (e2e-deployer) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   2542004
HEIGHT:     3
STORAGE DELTA:  217 bytes
STORAGE FEE:    21700ugnot
TOTAL TX COST:  26700ugnot
EVENTS:     [{"type":"Initialized","attrs":[{"key":"buyer","value":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf"},{"key":"seller","value":"g10pqczallfdpelhl5lc5ea0dfywmq4v780ypluc"},{"key":"arbiter","value":"g1snx92kfkzcmnsv6g7pn7ax0khjyxt5fmawthdf"},{"key":"price","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"},{"bytes_delta":217,"fee_delta":{"denom":"ugnot","amount":21700},"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    8tvNyQ1O6AhTxHNu3hlGL11KD1YtgYWNx0YOZ++CejI=
StateName() after Initialize: height: 0
data: ("Created" string)
=== B2 Deposit exact price (e2e-buyer) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   2507270
HEIGHT:     5
EVENTS:     [{"from":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf","to":"g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5","coins":[{"denom":"ugnot","amount":1000000}]},{"type":"Deposited","attrs":[{"key":"buyer","value":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf"},{"key":"amount","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    4eghDC4iDlOkIpLBVhIa7EaKHNzOFcLbZYfCly9kxYI=
StateName() after Deposit: height: 0
data: ("Funded" string)
realm balance after Deposit: height: 0 data: "1000000ugnot" 
buyer after Deposit: height: 0 data: "9999998995000ugnot" 
=== B3 Refund (e2e-arbiter) ===
Enter password.



OK!
GAS WANTED: 5000000
GAS USED:   3075076
HEIGHT:     7
STORAGE DELTA:  5 bytes
STORAGE FEE:    500ugnot
TOTAL TX COST:  5500ugnot
EVENTS:     [{"from":"g1ng4ps83306kw2qzh0k7jvn4flfn5km8xtd9xn5","to":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf","coins":[{"denom":"ugnot","amount":1000000}]},{"type":"Refunded","attrs":[{"key":"buyer","value":"g1am9hnlcpv0vxdddrjue9dhzvdvdjgky4xnsaaf"},{"key":"amount","value":"1000000"}],"pkg_path":"gno.land/r/dev/escrow"},{"bytes_delta":5,"fee_delta":{"denom":"ugnot","amount":500},"pkg_path":"gno.land/r/dev/escrow"}]
INFO:       
TX HASH:    /dDJ6P1uiTEmm9B/rDFPsj/i50wuKgca7tMusO0Ewag=
StateName() after Refund: height: 0
data: ("Refunded" string)
TotalPaid() after Refund: height: 0
data: (1000000 int64)
buyer after Refund (expect +1000000 vs B2): height: 0 data: "9999999995000ugnot" 
seller after Refund (expect unchanged vs B0): height: 0 data: "10000000000000ugnot" 
realm after Refund (expect empty): height: 0 data: "" 
=== B4 double Refund (e2e-arbiter) — expect rejection ===
Enter password.
GAS WANTED: 5000000
GAS USED:   1242502
HEIGHT:     0
EVENTS:     []
INFO:       vm.version=v1.8.1, suggested gas-wanted (gas used + 5%): 1304628
TX HASH:    
--= Error =--
Data: escrow: invalid state (want Funded, have Refunded)
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - deliver transaction failed: log:msg:0,success:false,log:--= Error =--
Data: errors.FmtError{format:"escrow: invalid state (want Funded, have Refunded)", args:[]interface {}(nil)}
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - VM panic: escrow: invalid state (want Funded, have Refunded)
Stacktrace:
panic: escrow: invalid state (want Funded, have Refunded)
Refund at gno.land/r/dev/escrow/escrow.gno:167


Stack Trace:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:88
    1  /__w/gno/gno/tm2/pkg/errors/errors.go:103
    2  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1567
    3  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1521
    4  /__t/go/1.25.9/x64/src/runtime/panic.go:783
    5  /__w/gno/gno/gnovm/pkg/gnolang/machine.go:1891
... 28 more lines elided,events:[]
--= /Error =--

StateName() after double-Refund attempt: height: 0
data: ("Refunded" string)
TotalPaid() after double-Refund attempt: height: 0
data: (1000000 int64)
realm balance after double-Refund attempt: height: 0 data: "" 
=== B5 Release after Refund (e2e-buyer) — expect rejection ===
Enter password.
GAS WANTED: 5000000
GAS USED:   1242532
HEIGHT:     0
EVENTS:     []
INFO:       vm.version=v1.8.1, suggested gas-wanted (gas used + 5%): 1304659
TX HASH:    
--= Error =--
Data: escrow: invalid state (want Funded, have Refunded)
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - deliver transaction failed: log:msg:0,success:false,log:--= Error =--
Data: errors.FmtError{format:"escrow: invalid state (want Funded, have Refunded)", args:[]interface {}(nil)}
Msg Traces:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:103 - VM panic: escrow: invalid state (want Funded, have Refunded)
Stacktrace:
panic: escrow: invalid state (want Funded, have Refunded)
Release at gno.land/r/dev/escrow/escrow.gno:142


Stack Trace:
    0  /__w/gno/gno/tm2/pkg/errors/errors.go:88
    1  /__w/gno/gno/tm2/pkg/errors/errors.go:103
    2  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1567
    3  /__w/gno/gno/gno.land/pkg/sdk/vm/keeper.go:1521
    4  /__t/go/1.25.9/x64/src/runtime/panic.go:783
    5  /__w/gno/gno/gnovm/pkg/gnolang/machine.go:1891
... 28 more lines elided,events:[]
--= /Error =--

StateName() after Release-after-Refund attempt: height: 0
data: ("Refunded" string)
TotalPaid() after Release-after-Refund attempt: height: 0
data: (1000000 int64)
buyer balance after Release-after-Refund attempt: height: 0 data: "9999999995000ugnot" 
realm balance after Release-after-Refund attempt: height: 0 data: "" 
=== END CHAIN B ===
```

---

## Test report (PM final review, 2026-12-09)

**Verdict: ✅ GO — reference build validated.** Full log:
[`BUILD-LOG.md`](BUILD-LOG.md).

- **Gno realm tests — 28/28 PASS.** `gno test -v .` (gno v1.8.1):
  28 `--- PASS`, 0 FAIL/SKIP, 17.61s. Re-run independently by the PM
  (not just the QA gate). `gno fmt -diff` clean, `gno lint` clean.
  The state-before-role fix (QA gate FAIL 26/28 → fix 2026-12-09) is
  present in `escrow.gno` (`Deposit` checks state before role).
- **E2E (§5.4) — verified.** Chains A (Release path + stray dust) and
  B (Refund path) ran on two fresh gnodev chains; all §5.4 claims
  verified vs logs/code by QA, logs preserved in this README above.
  All 6 invariants covered (unit + E2E backstop).
- **Frontend — Node e2e driver 12/12 PASS** (`npm run test:e2e`,
  `scripts/test-e2e.ts`), run twice on fresh chains; gnoweb fallback
  PASS; `tsc -b --noEmit` clean and `vite build` succeeds (re-run by
  the PM: ✓ built in 19.55s, JS 1,415.34 kB / 417.76 kB gzip).
  Details: [`frontend/README.md`](frontend/README.md).
- **Gas & economics — see [`ANALYSIS.md`](ANALYSIS.md).** Per-call gas
  (gnodev, authoritative): Initialize 2,542,004; Deposit 2,507,270;
  Release 3,075,310; Refund 3,075,076. Economics reconciled exactly
  on both chains. 8 items could NOT be verified — ANALYSIS.md §4.
- **Not tested:** Adena in a real browser (no live browser available
  to a subagent); Onyx testnet deliberately unwired (local devnet
  only). See BUILD-LOG.md §4 for the full open-items list.
