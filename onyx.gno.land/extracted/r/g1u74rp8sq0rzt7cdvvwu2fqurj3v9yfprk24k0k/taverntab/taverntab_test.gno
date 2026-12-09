// Package taverntab — TDD test suite for the Tavern Tab realm (v2, the
// Tavern Board: one realm, many independent escrows).
//
// Written FIRST, before the v2 taverntab.gno exists (TDD, Superpowers).
// Every test here must FAIL until Backend delivers the v2 realm, then go
// green. The v1 suite (escrow_test.gno, 28 tests, validated 28/28 PASS)
// is SUPERSEDED, not patched — it is preserved untouched in the
// reference build
// (~/workspace/bounty-hunters/web3-knowledge/reference-gno-realm/).
//
// Source of truth: DESIGN.md v2 §2 (spec, panic strings §2.6), §2.9
// (invariants I1–I12), §5.1 (unit tests 1–40), §5.2 (table tests),
// §5.3 (sequence enumeration), §6.3 (frozen interface contract).
// Test names follow §5.1 exactly; extra tests beyond the numbered list
// are marked EXTRA and say why. Omitted §5.1 tests are listed under
// "Design deviations" below with the reason — they are NOT silently
// dropped.
//
// Harness patterns (carried from v1, grounded in live realms):
//
//   - testAddress(): deterministic bech32 addresses from a short name,
//     copied from vault_test.gno (stdlib crypto/bech32 only — no
//     gno.land/p/... imports, per DESIGN §3.1).
//
//   - assertAborts(): revive()-based abort catcher, copied from
//     vault_test.gno — a panic across a realm boundary can ONLY be caught
//     by revive(); plain recover() cannot catch it (DESIGN §5.0).
//
//   - Caller switching: asUser(cur, addr) / asCodeRealm(cur, path) —
//     plain helpers taking `cur` (vault's asUser pattern). NEVER call
//     testing.SetRealm directly inside a revive() closure: in v1.8.1 the
//     override mutates the calling frame's cur in place (see
//     gnovm/tests/stdlibs/testing/context_testing.go X_setContext) and a
//     revive closure's frame does not share the captured `cur`, so the
//     override never reaches cross(cur) — proven by the first v1 run.
//     SetRealm in a normal frame (test body or plain helper) works.
//
//   - MsgRun-shaped caller: testing.NewCodeRealm("gno.land/r/evil/proxy")
//     (ward_test.gno TestSecurityGuardsAndSpoofingBlocked).
//
//   - Balances: banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
//     (ward/vault). testing.SetOriginSend only sets envelope metadata —
//     the VM moves NO coins — so every successful Deposit is followed by
//     testing.IssueCoins(realm, price) to simulate the coins arriving.
//     All balance assertions are DELTAS: the VM is shared across tests and
//     bank balances accumulate (ward/vault isolation note).
//
//   - Render() is a PLAIN function: its panics are ordinary Go panics,
//     caught with defer/recover (DESIGN §5.0), never revive().
//
//   - Every test starts with resetState(): package vars are shared across
//     tests exactly like on-chain state across transactions.
//
// Store shape assumed (DESIGN §3.1 fallback — see [VERIFY] (h) below):
// the realm stores deals in `deals map[int64]Deal` plus an append-only
// `dealIDs []int64` in creation order, with `nextID int64`,
// `openCount int64`, `deployer address`. Backend MUST use exactly these
// internal names (or update resetState/checkAggregate to match — the
// tests' assertions are the contract, the var names are wiring).
//
// nextID assumption (see [VERIFY] (i) below): the `nextID` var starts at
// 1. resetState() sets it to 1. Tests assert ONLY getter behaviour
// (DealCount/NextID/DealExists), never the var's value.
//
// Design deviations (QA decisions, each recorded here — the suite does
// NOT silently diverge from DESIGN §5.1):
//
//   - D-QA1 — §5.1 #18/#19/#25 (Release/Refund success: seller/buyer
//     balance +price, terminal transition, openCount decrement) and #30
//     (TestReleasePaysOnlyItsOwnSeller) are NOT unit tests on this
//     toolchain and are OMITTED from this file. Reason (v1-proven, 7
//     probes, 2026-12-09 — carried over, same toolchain v1.8.1):
//     each crossing call runs under its own message context whose
//     banker holds ONLY that call's OriginSend. A successful
//     Release/Refund must have an empty OriginSend (the realm rejects
//     attached coins) but must SendCoins(price) — its SendCoins panics
//     with a native Go panic ("source address ... has; cannot send
//     ...ugnot") that revive cannot catch and that crashes the test
//     binary. A test that calls Release on a Funded deal therefore
//     cannot pass, cannot fail cleanly — it kills the suite. The
//     balance half (I4) and the terminal transitions (I2) are verified
//     ONLY by the gnodev end-to-end check (DESIGN §5.4) and the testnet
//     smoke (QA-PLAN §3 steps 6–8). Unit tests cover the state/role/
//     amount halves and skip would-succeed payout steps in sequences
//     (see tryCall). Writing #18/#19/#25/#30 as vacuous pass-through
//     tests would be dishonest — a test that cannot fail tested nothing.
//
//   - D-QA2 — §5.1 #22/#27 (Release/RefundRejectsTwice, AfterRefund,
//     AfterRelease) are implemented as GUARD tests: the deal is placed
//     in a terminal state by direct store write (forceTerminal —
//     same store effect as a completed payout, minus SendCoins),
//     then the second call must abort "tavern: invalid state". This
//     tests the guard logic (the code under test), not the transition:
//     the transition itself is E2E-only per D-QA1. v1 omitted these
//     entirely; the guard half is real coverage, so v2 keeps it in
//     this explicit form.
//
//   - D-QA3 — §5.1 #33 (ListOpenIDs "3,2" after release #1) uses
//     forceTerminal for deal #1 for the same reason: the listing logic
//     under test reads deal states, and forceTerminal puts the deal in
//     Released exactly as Release would (same store effect). The
//     transition is E2E-only.
//
//   - D-QA4 — §5.1 #37 (OpenCountTracksLifecycle) is implemented for
//     its executable prefix only: create ×2 → 2, deposit one → still 2.
//     The release/refund decrement half cannot run in unit tests
//     (D-QA1) and is E2E-only; asserting it after forceTerminal would
//     test QA's own helper, not the realm.
//
//   - D-QA5 — TestCrossDealTwoSequences prunes the caller set to
//     {buyerA, buyerB, arbiterA, arbiterB, stranger}: sellers are
//     role-equivalent to stranger for every money function (a seller
//     is never authorised for Deposit, Release, or Refund), so
//     including them would only duplicate stranger outcomes. 5 callers
//     × 3 functions × 2 deals = 30 atoms, 900 ordered pairs. Recorded
//     here per DESIGN §5.3's pruning rule.
//
// Filetests BLOCKED (v1.8.1, carried from v1 — see [VERIFY] (f)): the
// §5.3 filetest is specified in DESIGN but NOT written here — restoring
// a filetest re-introduces the "1 build errors" RPC-download setup
// failure and would mask real failures. gnodev §5.4 is the backstop
// for I4's balance half, I2's terminal transitions, and the Events
// goldens.
//
// Invariant → test map (gate: every invariant covered, §5.4):
//
//	I1 balance conservation, per deal ... checkDealInvariants() after
//	  every sequence step; TestDepositMovesToFunded (state half);
//	  stray-dust retention after Release — E2E ONLY (D-QA1).
//	I2 terminal states absorbing, per deal ... guard tests #22/#27
//	  (D-QA2) + both enumerations (aborted calls move nothing;
//	  payout steps skipped); terminal TRANSITIONS — E2E ONLY (D-QA1).
//	I3 access control, per deal ......... TestCreateEscrowRejects*
//	  (#3–#8), TestDepositRejectsNonBuyer, TestReleaseRejectsSellerOr-
//	  Stranger, TestRefundRejectsBuyerOrSellerOrStranger,
//	  TestDepositRejectsMsgRunCaller (#16), TestDeployerHasNoPowers
//	  (#40), + both enumerations (5 callers x 3 functions x 2 deals).
//	I4 exact payout, per deal ........... NOT COVERED by any green unit
//	  test (D-QA1 — the payout filetests are BLOCKED; gnodev §5.4
//	  backstop only). Unit tests assert only the state half
//	  (totalPaid == price) via checkDealInvariants after Deposit.
//	I5 state/funds consistency, per deal  checkDealInvariants() +
//	  checkAggregate() after every sequence step;
//	  TestCreateEscrowAssignsSequentialIDs (roles/price/title
//	  immutable — getters re-read after later calls).
//	I6 payment-envelope integrity ....... TestDepositRejectsWrongValue,
//	  TestDepositRejectsWrongDenomOrMultiCoin, TestDepositAmountTable,
//	  TestRelease/RefundRejectsAttachedCoins,
//	  TestDepositRejectsMsgRunCaller, TestCreateEscrowRejectsAttached-
//	  Coins, TestStrayCoinsDoNotChangeState.
//	I7 ID allocation .................... TestCreateEscrowAssignsIDOne,
//	  TestCreateEscrowAssignsSequentialIDs, TestDealExistsBoundaries,
//	  TestGettersPanicOnUnknownDeal.
//	I8 aggregate conservation ........... checkAggregate() after every
//	  sequence step (sum of totalPaid over terminal deals; realm
//	  balance >= sum of Funded prices where the test banker can
//	  observe it); TestStrayCoinsDoNotChangeState (aggregate form).
//	I9 per-deal isolation ............... TestDepositWrongDealPrice
//	  (#17), TestCreateEscrowSecondDealIndependent (EXTRA),
//	  TestGettersReadOnlyTheirOwnDeal (EXTRA),
//	  TestCrossDealTwoSequences (§5.3); money half — E2E ONLY (D-QA1,
//	  #30 omitted).
//	I10 open-set consistency ............ TestListOpenIDsNewestFirst,
//	  TestListOpenIDsPagination, TestListOpenIDsEmptyBoard,
//	  TestOpenCountTracksLifecycle (executable prefix, D-QA4),
//	  checkAggregate() (OpenCount vs manual count after every step).
//	I11 creation integrity .............. TestCreateEscrow* (#1–#9),
//	  TestCreatePriceTable, TestTitleLengthTable.
//	I12 bounded discovery ............... TestListOpenIDsRejectsBad-
//	  LimitOffset, TestListOpenIDsEmptyBoard, TestRenderShowsBoard
//	  (20-deal cap — see test comment), TestRenderEscapesTitle.
//	  The MAX_SCAN=500 window itself cannot be observed from a unit
//	  test with a small board (it is a cost bound, not a behaviour);
//	  it is verified by the Data Analyst's gas measurements (§5.3).
//
// [VERIFY] items — resolved on this run (toolchain v1.8.1) unless
// marked OPEN:
//
//	(a) RESOLVED (carried from v1): "tavern: invalid state (want <X>,
//	    have <Y>)" renders with STATE NAMES (e.g. "want Funded, have
//	    Created") — verified live in v1; wrong-state tests match the
//	    substring only (assertAbortsContains).
//	(b) RESOLVED (carried from v1, DESIGN v2 amendment A9): the
//	    state-before-role fix landed 2026-12-09 (28/28 green); the
//	    stale header comment was updated by QA in Phase 1. In v2
//	    the check order generalises to envelope → existence → state
//	    → role → amount (DESIGN §2.5); this suite pins the order with
//	    dedicated sub-cases (state-before-role, existence-before-
//	    amount, envelope-before-existence).
//	(c) RESOLVED (carried from v1): IsUserCall() returns true for
//	    NewUserRealm and false for NewCodeRealm in unit tests.
//	(d) Events cannot be asserted from unit tests (no API), and the
//	    filetest // Events: golden is BLOCKED with the filetests —
//	    so NO automated event assertion exists on this toolchain.
//	    Events are verified only via gnodev §5.4 (tx logs) until
//	    filetests are unblocked.
//	(e) RESOLVED — DROPPED in DESIGN v2 (amendment A8). The v1 dead
//	    string "escrow: not initialized yet" is gone with Initialize;
//	    the whole "escrow: " prefix is retired. Grep gate (§5.4):
//	    no retired v1 string appears in taverntab.gno.
//	(f) Filetests BLOCKED (carried from v1, still open): the runner
//	    tries to download gno.land/r/dev/taverntab from the mainnet
//	    RPC (TLS fails through the VM egress proxy). With no filetests
//	    in the tree the run reports "0 build errors"; the setup
//	    failure returns if filetests are restored. Gate on "0 test
//	    errors", not exit 0, while any filetest import exists.
//	(g) GNOROOT quirk (carried from v1): the installed binary bakes
//	    GNOROOT="/__w/gno/gno" (does not exist); `gno test` fails
//	    setup until GNOROOT="$HOME/.gno/src" is exported. Working
//	    invocation: export PATH="$PATH:$HOME/.gno/bin"
//	    GNOROOT="$HOME/.gno/src"; gno test -v . (from the realm dir).
//	(h) RESOLVED by QA 2026-12-09 — deal store [VERIFY] (DESIGN §3.1,
//	    §9): the PRIMARY (avl.Tree as Gno stdlib) FAILS. There is no
//	    `avl` package in the v1.8.1 stdlib (gnovm/stdlibs/ lists
//	    bufio/bytes/chain/crypto/encoding/errors/hash/html/io/math/
//	    net/path/regexp/sort/strconv/strings/sys/time/unicode — no
//	    avl; stdlibs.go registers no avl). The only AVL in the tree
//	    is `gno.land/p/nt/avl/v0` (gnovm/tests/files/avl0.gno
//	    imports it) — a `gno.land/p/...` package, which DESIGN §3.1
//	    forbids for the store ("If Backend finds itself importing
//	    anything from gno.land/p/, that is a scope alarm"). The
//	    `filetests/extern/...` AVL is test-fixture-only, not
//	    importable by a realm. CONCLUSION: Backend MUST use the
//	    §3.1 FALLBACK (`map[int64]Deal` + append-only `[]int64`).
//	    No design change needed (the interface contract §2.5 does
//	    not depend on the container); Backend records the choice as
//	    a DESIGN amendment (§8.8 / §11). This suite assumes the
//	    fallback store vars (see "Store shape assumed" above).
//	(i) RESOLVED 2026-12-09 — nextID start value (DESIGN §2.4/§2.2 vs
//	    §2.5/§5.1 #1/I7): DESIGN amendment A12 records "starts 1"
//	    (the var is the next ID to assign; init sets nextID = 1;
//	    DealCount() == nextID-1; NextID() == nextID; CreateEscrow
//	    does "id = nextID then nextID++"). This suite's resetState()
//	    (nextID = 1) matches the shipped realm; 49/49 green.
//	(j) RESOLVED by QA 2026-12-09 — `gno test` flags (DESIGN §9):
//	    `gno test --help` lists NO -cover flag and states
//	    "Benchmark and fuzz functions aren't supported yet". The
//	    §5.4 coverage gate is therefore the panic-string + function
//	    matrix, not a coverage percentage. Filetests remain blocked
//	    per (f).
//	(k) RESOLVED 2026-12-09 — title length is BYTES (DESIGN
//	    amendment A14): Gno len(string) counts bytes. The realm
//	    enforces len(title) 1–80 bytes; this suite tests ASCII
//	    boundaries only (0/1/80/81) and does NOT pin multibyte
//	    behaviour. The frontend's client-side check must count bytes
//	    the same way (DESIGN §6.1).
package taverntab

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strconv"
	"strings"
	"testing"
)

// ---------------------------------------------------------------------------
// Fixture addresses, prices, titles + baseline state
// ---------------------------------------------------------------------------

// Demo prices from the coordinator decisions (2026-12-09): the demo tab
// is 1 GNOT; the Onyx seed tabs are 1 / 0.5 / 2 GNOT (DESIGN §4.4 step 4).
const testPrice int64 = 1000000

const testPrice2 int64 = 500000

const testPrice3 int64 = 2000000

const maxInt64 int64 = int64(9223372036854775807)

// Seed-tab titles (coordinator decision, DESIGN §4.4 step 4).
const testTitle = "Fix my landing page"

const testTitle2 = "Design a logo for my café"

const testTitle3 = "Write a product launch post"

var (
	deployerAddr address
	buyerAddr    address
	sellerAddr   address
	arbiterAddr  address
	strangerAddr address
	buyer2Addr   address
	seller2Addr  address
	arbiter2Addr address
)

// testAddress derives a deterministic test address from a short name: the
// name padded to 20 bytes, bech32-encoded with HRP "g". Same construction
// as the canonical test helper (vault_test.gno).
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// repeatStr builds s repeated n times (no strings.Repeat dependency —
// keep the harness to the smallest proven stdlib surface).
func repeatStr(s string, n int) string {
	out := ""
	for i := 0; i < n; i++ {
		out += s
	}
	return out
}

// resetState reassigns ALL package globals to a known baseline. Every test
// MUST start with it — package vars are shared across tests. It also sets
// deployer explicitly: init()'s OriginCaller is empty while a unit test
// runs, so tests must never rely on init (DESIGN §5.0).
// nextID = 1: see header [VERIFY] (i) — the var starts at 1 so the first
// deal gets ID 1 via "id = nextID then nextID++" (DESIGN §2.5).
func resetState() {
	deployerAddr = testAddress("deployer")
	buyerAddr = testAddress("buyer")
	sellerAddr = testAddress("seller")
	arbiterAddr = testAddress("arbiter")
	strangerAddr = testAddress("stranger")
	buyer2Addr = testAddress("buyer2")
	seller2Addr = testAddress("seller2")
	arbiter2Addr = testAddress("arbiter2")
	deployer = deployerAddr
	nextID = 1
	deals = map[int64]Deal{}
	dealIDs = []int64{}
	openCount = 0
	testing.SetOriginSend(nil)
}

// asUser / asCodeRealm set the acting caller for the next crossing call.
// They MUST be plain helpers taking `cur` (vault's asUser pattern): calling
// testing.SetRealm directly inside a revive() closure does NOT work in
// v1.8.1 — SetRealm mutates the calling frame's cur in place (see
// gnovm/tests/stdlibs/testing/context_testing.go X_setContext), and a
// revive closure's frame does not share the captured `cur` value, so the
// override never reaches cross(cur). A plain helper frame does share it.
// Every SetRealm in this file therefore goes through these two helpers.
// SetOriginSend is context-global and has no frame sensitivity.
func asUser(cur realm, caller address) {
	testing.SetRealm(testing.NewUserRealm(caller))
}

func asCodeRealm(cur realm, pkgPath string) {
	testing.SetRealm(testing.NewCodeRealm(pkgPath))
}

// ---------------------------------------------------------------------------
// Abort / success helpers
// ---------------------------------------------------------------------------

// abortString renders a revive() value as a string for comparison.
func abortString(t *testing.T, r interface{}) string {
	got, ok := r.(string)
	if !ok {
		if err, ok := r.(error); ok {
			got = err.Error()
		} else {
			t.Fatalf("expected a string abort value, got %v (%T)", r, r)
		}
	}
	return got
}

// assertAborts fails unless fn aborts (across a realm boundary, caught by
// revive) with EXACTLY msg. Copy of vault_test.gno's assertAborts.
func assertAborts(t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort %q, function did not abort", msg)
	}
	if got := abortString(t, r); got != msg {
		t.Fatalf("expected abort %q, got %q", msg, got)
	}
}

// assertAbortsContains is assertAborts with substring matching — used only
// where DESIGN §2.6 leaves part of the message dynamic (the invalid-state
// want/have rendering, [VERIFY] (a) above).
func assertAbortsContains(t *testing.T, wantSub string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort containing %q, function did not abort", wantSub)
	}
	if got := abortString(t, r); !strings.Contains(got, wantSub) {
		t.Fatalf("expected abort containing %q, got %q", wantSub, got)
	}
}

// mustSucceed runs fn via revive and fails the test if fn aborts. Wrapping
// success-path crossing calls this way keeps one unexpected abort from
// killing the whole test binary (an uncaught cross-realm panic aborts the
// binary, not just the test).
func mustSucceed(t *testing.T, what string, fn func()) {
	if r := revive(fn); r != nil {
		t.Fatalf("expected %s to succeed, got abort %v", what, r)
	}
}

// renderMustNotPanic calls the PLAIN function Render and fails the test if
// it panics. Plain-function panics are ordinary Go panics caught with
// defer/recover (DESIGN §5.0) — revive() does NOT catch them. The Fatalf
// runs outside the deferred function so it fails cleanly.
func renderMustNotPanic(t *testing.T, path string) (out string) {
	panicked := false
	var panicVal interface{}
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
				panicVal = r
			}
		}()
		out = Render(path)
	}()
	if panicked {
		t.Fatalf("Render(%q) panicked: %v", path, panicVal)
	}
	return out
}

// getterMustNotPanic calls a PLAIN per-deal getter and fails the test if it
// panics. Same recover-based mechanism as renderMustNotPanic.
func getterMustNotPanic(t *testing.T, what string, fn func()) {
	panicked := false
	var panicVal interface{}
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
				panicVal = r
			}
		}()
		fn()
	}()
	if panicked {
		t.Fatalf("%s panicked: %v", what, panicVal)
	}
}

// ---------------------------------------------------------------------------
// Balance + invariant oracles
// ---------------------------------------------------------------------------

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

// dealSnapshot captures all 8 fields of one deal for I9 isolation checks.
type dealSnapshot struct {
	buyer     address
	seller    address
	arbiter   address
	price     int64
	state     int
	totalPaid int64
	title     string
}

func snapshotDeal(id int64) dealSnapshot {
	return dealSnapshot{
		buyer:     DealBuyer(id),
		seller:    DealSeller(id),
		arbiter:   DealArbiter(id),
		price:     DealPrice(id),
		state:     DealState(id),
		totalPaid: DealTotalPaid(id),
		title:     DealTitle(id),
	}
}

// assertDealUnchanged fails if any field of deal id differs from snap.
// The I9 oracle: a call naming another deal must leave this deal alone.
func assertDealUnchanged(t *testing.T, id int64, snap dealSnapshot, where string) {
	now := snapshotDeal(id)
	if now != snap {
		t.Fatalf("I9: %s: deal %d changed: before %+v after %+v", where, id, snap, now)
	}
}

// checkDealInvariants asserts I1 (balance conservation, totalPaid form),
// I2 (state range) and the state part of I5 for ONE deal after a step.
func checkDealInvariants(t *testing.T, id int64, where string) {
	st := DealState(id)
	pr := DealPrice(id)
	tp := DealTotalPaid(id)
	if st < Created || st > Refunded {
		t.Fatalf("I1/I2/I5: %s: deal %d state %d out of range [1,4]", where, id, st)
	}
	if tp < 0 || tp > pr {
		t.Fatalf("I1: %s: deal %d totalPaid %d outside [0, price %d]", where, id, tp, pr)
	}
	if st == Released || st == Refunded {
		if tp != pr {
			t.Fatalf("I1: %s: deal %d terminal state %d but totalPaid %d != price %d", where, id, st, tp, pr)
		}
	} else if tp != 0 {
		t.Fatalf("I1: %s: deal %d non-terminal state %d but totalPaid %d != 0", where, id, st, tp)
	}
}

// checkAggregate asserts I8 (aggregate conservation, test-observable half)
// and I10 (open-set consistency, counter half) over the whole board:
// OpenCount() must equal a manual count of Created/Funded deals, and the
// sum of totalPaid over terminal deals must equal the sum of their prices
// (each terminal deal's totalPaid == its price is asserted per deal by
// checkDealInvariants; this sums them). The realm-balance half of I8
// (balance >= sum of Funded prices) is asserted where the test banker can
// observe it (TestStrayCoinsDoNotChangeState seeds it); the live-balance
// half is E2E-only (D-QA1).
func checkAggregate(t *testing.T, where string) {
	manualOpen := int64(0)
	var terminalPaid int64
	var terminalPrices int64
	for id := int64(1); id <= DealCount(); id++ {
		st := DealState(id)
		if st == Created || st == Funded {
			manualOpen++
		}
		if st == Released || st == Refunded {
			terminalPaid += DealTotalPaid(id)
			terminalPrices += DealPrice(id)
		}
	}
	if OpenCount() != manualOpen {
		t.Fatalf("I10: %s: OpenCount() %d != manual open count %d", where, OpenCount(), manualOpen)
	}
	if terminalPaid != terminalPrices {
		t.Fatalf("I8: %s: sum totalPaid over terminal deals %d != sum of their prices %d", where, terminalPaid, terminalPrices)
	}
}

// checkDealImmutable asserts the I5 immutability clause for one deal: no
// call may change buyer/seller/arbiter/price/title once set by
// CreateEscrow. `want` is the snapshot taken at creation.
func checkDealImmutable(t *testing.T, id int64, want dealSnapshot, where string) {
	now := snapshotDeal(id)
	if now.buyer != want.buyer || now.seller != want.seller || now.arbiter != want.arbiter || now.price != want.price || now.title != want.title {
		t.Fatalf("I5: %s: deal %d roles/price/title changed: before %+v after %+v", where, id, want, now)
	}
}

// snapshotBalances records [seller, buyer, arbiter, realm] ugnot balances.
// All balance assertions in this suite are deltas against a snapshot: the
// VM is shared across tests and absolute balances accumulate.
func snapshotBalances(cur realm) [4]int64 {
	return [4]int64{balanceOf(sellerAddr), balanceOf(buyerAddr), balanceOf(arbiterAddr), balanceOf(cur.Address())}
}

// assertStepBalances is the per-step balance oracle for the sequence
// enumerations (test-body banker view): NO step may move funds. That is
// the correct oracle here, proven by v1 probes (2026-12-09, P2/P6/P7): a
// crossing call — successful Deposit, aborted Deposit, aborted Release —
// never touches the test-body banker (SetOriginSend is envelope metadata
// only; the per-message banker is discarded after the call). So a
// successful Deposit, an aborted call, and a skipped payout step all
// leave every balance unchanged. The Deposit CREDIT itself (realm +price)
// is proven by TestDepositMovesToFunded (which seeds via IssueCoins) and
// the payout amounts (I4) by the gnodev end-to-end check (§5.4) — the
// filetests that were meant to prove them are BLOCKED on v1.8.1 (see the
// header note). If a future realm change ever makes a sequence step move
// test-body funds, this oracle catches it.
func assertStepBalances(t *testing.T, fn string, aborted, skipped bool, before, after [4]int64) {
	if before != after {
		t.Fatalf("I2: %s (aborted=%v skipped=%v) moved balances: before %v after %v", fn, aborted, skipped, before, after)
	}
}

// ---------------------------------------------------------------------------
// Call helpers — each sets the acting user INSIDE the closure that also
// makes the crossing call (the override attaches to that frame only).
// ---------------------------------------------------------------------------

// createAs creates a deal as caller and returns the new id. The return
// value is captured from the crossing call AND cross-checked against
// NextID()-1 (the Frontend contract's derivation, DESIGN §2.5) — if the
// toolchain does not surface a MsgCall return value to the test, the
// mismatch fails loudly here instead of silently passing a wrong id.
func createAs(cur realm, t *testing.T, caller, seller, arbiter address, price int64, title string) int64 {
	var id int64
	mustSucceed(t, "CreateEscrow", func() {
		asUser(cur, caller)
		testing.SetOriginSend(nil)
		id = CreateEscrow(cross(cur), seller, arbiter, price, title)
	})
	if id != NextID()-1 {
		t.Fatalf("CreateEscrow returned id %d but NextID()-1 is %d (DealCount %d)", id, NextID()-1, DealCount())
	}
	return id
}

func depositAs(cur realm, t *testing.T, caller address, id, amount int64) {
	mustSucceed(t, "Deposit", func() {
		asUser(cur, caller)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	// SetOriginSend is envelope metadata only — the VM moves no coins.
	// Seed the TEST-BODY banker so the balance oracle can observe the
	// Deposit credit (realm +price in the test-body view). Crossing calls
	// never see this seed (per-message banker — see the header note), so
	// it does NOT fund a later Release/Refund.
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// NOTE: releaseAs/refundAs helpers do NOT exist: no unit test may execute
// a successful Release/Refund (see D-QA1 in the header). Only
// createAs/depositAs remain.

// setupDeal runs CreateEscrow with the standard actors/price/title and
// returns the new id. Tests call resetState() first.
func setupDeal(cur realm, t *testing.T) int64 {
	return createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
}

// setupFunded runs setupDeal + an exact-price Deposit by the buyer.
func setupFunded(cur realm, t *testing.T) int64 {
	id := setupDeal(cur, t)
	depositAs(cur, t, buyerAddr, id, testPrice)
	return id
}

// setupTwoDeals creates two deals with different buyers, sellers,
// arbiters, prices and titles, and returns their ids (A, B).
func setupTwoDeals(cur realm, t *testing.T) (int64, int64) {
	idA := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
	idB := createAs(cur, t, buyer2Addr, seller2Addr, arbiter2Addr, testPrice2, testTitle2)
	return idA, idB
}

// forceTerminal places deal id in a terminal state by direct store write:
// the same store effect as a completed Release/Refund (state flip,
// totalPaid = price, openCount--), MINUS the SendCoins payout, which a
// unit test cannot execute (D-QA1). Use ONLY for guard tests (#22/#27),
// listing tests (#33) and Render tests that need a settled deal —
// NEVER as proof that the transition itself works; the transition is
// E2E-only. If the realm ever exposes a test-only setter, delete this.
func forceTerminal(t *testing.T, id int64, terminalState int) {
	if terminalState != Released && terminalState != Refunded {
		t.Fatalf("forceTerminal: %d is not a terminal state", terminalState)
	}
	d := deals[id]
	if d.State != Funded {
		t.Fatalf("forceTerminal: deal %d must be Funded (have state %d) before forcing terminal", id, d.State)
	}
	d.State = terminalState
	d.TotalPaid = d.Price
	deals[id] = d
	openCount--
}

// tryCall attempts one crossing call as the given caller on deal id and
// reports whether it aborted (and with what message), or whether it was
// SKIPPED. Deposit attempts always carry the exact-price envelope for
// that deal, so success depends only on caller + state; Release/Refund
// attempts carry no coins.
// A would-succeed payout (Release/Refund in Funded by an authorized
// caller with no attached coins) is NOT executed: it cannot succeed in a
// unit test — the crossing call's banker holds only that call's OriginSend
// (nil here), so SendCoins panics with a native Go panic that revive
// cannot catch and that crashes the test binary. Skipping is recorded
// explicitly (skipped=true, msg "payout-skipped") so the enumeration
// still verifies the step's PRECONDITIONS (deal Funded, caller
// authorized) and the invariants around it; the payout EXECUTION and the
// terminal-state transitions are verified ONLY by the gnodev end-to-end
// check (§5.4) — the filetests that were meant to prove them are BLOCKED
// (see the header note).
func tryCall(cur realm, fn string, caller address, id int64) (aborted, skipped bool, msg string) {
	if DealState(id) == Funded {
		if fn == "Release" && (caller == DealBuyer(id) || caller == DealArbiter(id)) {
			return false, true, "payout-skipped"
		}
		if fn == "Refund" && caller == DealArbiter(id) {
			return false, true, "payout-skipped"
		}
	}
	var send chain.Coins
	if fn == "Deposit" {
		send = chain.Coins{{Denom: "ugnot", Amount: DealPrice(id)}}
	}
	r := revive(func() {
		asUser(cur, caller)
		testing.SetOriginSend(send)
		switch fn {
		case "Deposit":
			Deposit(cross(cur), id)
		case "Release":
			Release(cross(cur), id)
		case "Refund":
			Refund(cross(cur), id)
		default:
			panic("test bug: unknown function " + fn)
		}
		testing.SetOriginSend(nil)
	})
	if r != nil {
		// Render the abort value without t: tryCall must never fail the
		// test itself — an abort is an expected sequence outcome.
		if s, ok := r.(string); ok {
			return true, false, s
		}
		if err, ok := r.(error); ok {
			return true, false, err.Error()
		}
		return true, false, "non-string abort value"
	}
	// NOTE: NO IssueCoins after a successful Deposit here — sequences
	// assert the no-movement oracle (see assertStepBalances). Seeding
	// after a crossing call has harness side effects (it credited the
	// buyer as well as the realm in the first v1 sequence run, and it
	// wipes pre-existing realm funds — v1 probes P4/P7, 2026-12-09), so
	// sequences deliberately do not seed. depositAs (used by the
	// non-sequence tests) still seeds, for TestDepositMovesToFunded's
	// realm-credit assertion.
	return false, false, ""
}

// seqCall is one step of an enumerated call sequence (single deal).
type seqCall struct {
	fn     string
	caller address
}

// runSequence resets to a fresh Created deal, runs the calls in order,
// and asserts the invariants + aggregate + the per-step balance oracle
// after EVERY step. Any sequence that breaks I1–I6/I8/I10 fails here,
// whichever call in the sequence did it. Payout steps are SKIPPED
// (never executed — see tryCall), so the enumeration proves everything
// EXCEPT the payout execution and the post-payout terminal transitions,
// which ONLY the gnodev end-to-end check (§5.4) verifies (the filetests
// that were meant to prove them are BLOCKED — see the header note).
func runSequence(cur realm, t *testing.T, seq []seqCall) {
	resetState()
	id := setupDeal(cur, t)
	created := snapshotDeal(id)
	checkDealInvariants(t, id, "sequence start")
	checkAggregate(t, "sequence start")
	for i, c := range seq {
		before := snapshotBalances(cur)
		aborted, skipped, _ := tryCall(cur, c.fn, c.caller, id)
		after := snapshotBalances(cur)
		assertStepBalances(t, c.fn, aborted, skipped, before, after)
		where := "step " + strconv.Itoa(i) + " (" + c.fn + ")"
		checkDealInvariants(t, id, where)
		checkDealImmutable(t, id, created, where)
		checkAggregate(t, where)
	}
}

// xseqCall is one step of a cross-deal enumerated sequence: a function,
// a caller, and the deal it names.
type xseqCall struct {
	fn     string
	caller address
	deal   int64
}

// runCrossSequence resets to two fresh Created deals (A and B, different
// buyers/sellers/arbiters/prices), runs the calls in order, and after
// EVERY step asserts: both deals' invariants (I1/I2/I5), the aggregate
// (I8/I10), the per-step balance oracle, AND isolation (I9) — the deal
// NOT named by the call must be byte-identical to before the call, and
// for aborted calls BOTH deals must be unchanged. Payout steps are
// SKIPPED (see tryCall).
func runCrossSequence(cur realm, t *testing.T, seq []xseqCall) {
	resetState()
	idA, idB := setupTwoDeals(cur, t)
	createdA := snapshotDeal(idA)
	createdB := snapshotDeal(idB)
	checkDealInvariants(t, idA, "cross start A")
	checkDealInvariants(t, idB, "cross start B")
	checkAggregate(t, "cross start")
	for i, c := range seq {
		snapA := snapshotDeal(idA)
		snapB := snapshotDeal(idB)
		before := snapshotBalances(cur)
		aborted, skipped, _ := tryCall(cur, c.fn, c.caller, c.deal)
		after := snapshotBalances(cur)
		assertStepBalances(t, c.fn, aborted, skipped, before, after)
		where := "cross step " + strconv.Itoa(i) + " (" + c.fn + " on deal " + strconv.FormatInt(c.deal, 10) + ")"
		if aborted || skipped {
			assertDealUnchanged(t, idA, snapA, where+" (aborted/skipped)")
			assertDealUnchanged(t, idB, snapB, where+" (aborted/skipped)")
		} else if c.deal == idA {
			assertDealUnchanged(t, idB, snapB, where)
		} else {
			assertDealUnchanged(t, idA, snapA, where)
		}
		checkDealInvariants(t, idA, where)
		checkDealInvariants(t, idB, where)
		checkDealImmutable(t, idA, createdA, where)
		checkDealImmutable(t, idB, createdB, where)
		checkAggregate(t, where)
	}
}

// ---------------------------------------------------------------------------
// §5.1 CreateEscrow — tests 1–9
// ---------------------------------------------------------------------------

// TestCreateEscrowAssignsIDOne — I7/I11: fresh board: DealCount()==0,
// NextID()==1, OpenCount()==0. Buyer creates → returns 1, DealCount()==1,
// NextID()==2, OpenCount()==1, DealExists(1), getters return the args,
// state Created, DealTotalPaid(1)==0. (Event assertion has NO automated
// path on this toolchain: unit tests cannot observe chain.Emit, and the
// filetest // Events: golden is BLOCKED — see the header note. Events are
// verified only via gnodev §5.4.)
func TestCreateEscrowAssignsIDOne(cur realm, t *testing.T) {
	resetState()
	if DealCount() != 0 || NextID() != 1 || OpenCount() != 0 {
		t.Fatalf("fresh board: DealCount %d NextID %d OpenCount %d, want 0/1/0", DealCount(), NextID(), OpenCount())
	}
	if DealExists(1) {
		t.Fatalf("fresh board: DealExists(1) is true")
	}
	id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
	if id != 1 {
		t.Fatalf("first deal id %d, want 1", id)
	}
	if DealCount() != 1 || NextID() != 2 || OpenCount() != 1 {
		t.Fatalf("after create: DealCount %d NextID %d OpenCount %d, want 1/2/1", DealCount(), NextID(), OpenCount())
	}
	if !DealExists(1) {
		t.Fatalf("DealExists(1) is false after create")
	}
	if DealBuyer(1) != buyerAddr || DealSeller(1) != sellerAddr || DealArbiter(1) != arbiterAddr {
		t.Fatalf("roles wrong: buyer %s seller %s arbiter %s", DealBuyer(1), DealSeller(1), DealArbiter(1))
	}
	if DealPrice(1) != testPrice || DealTitle(1) != testTitle {
		t.Fatalf("price/title wrong: price %d title %q", DealPrice(1), DealTitle(1))
	}
	if DealState(1) != Created || DealStateName(1) != "Created" {
		t.Fatalf("state %d (%q), want Created", DealState(1), DealStateName(1))
	}
	if DealTotalPaid(1) != 0 {
		t.Fatalf("totalPaid %d, want 0", DealTotalPaid(1))
	}
	if Deployer() != deployerAddr {
		t.Fatalf("Deployer() %s, want %s", Deployer(), deployerAddr)
	}
	checkDealInvariants(t, 1, "after create")
	checkAggregate(t, "after create")
}

// TestCreateEscrowAssignsSequentialIDs — I7: three creates → ids 1, 2, 3;
// DealCount()==3; no id reused.
func TestCreateEscrowAssignsSequentialIDs(cur realm, t *testing.T) {
	resetState()
	id1 := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
	id2 := createAs(cur, t, buyer2Addr, seller2Addr, arbiter2Addr, testPrice2, testTitle2)
	id3 := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice3, testTitle3)
	if id1 != 1 || id2 != 2 || id3 != 3 {
		t.Fatalf("ids %d %d %d, want 1 2 3", id1, id2, id3)
	}
	if DealCount() != 3 || NextID() != 4 || OpenCount() != 3 {
		t.Fatalf("DealCount %d NextID %d OpenCount %d, want 3/4/3", DealCount(), NextID(), OpenCount())
	}
	for _, id := range []int64{1, 2, 3} {
		if !DealExists(id) {
			t.Fatalf("DealExists(%d) is false", id)
		}
		checkDealInvariants(t, id, "sequential ids")
	}
	if DealPrice(1) != testPrice || DealPrice(2) != testPrice2 || DealPrice(3) != testPrice3 {
		t.Fatalf("prices wrong: %d %d %d", DealPrice(1), DealPrice(2), DealPrice(3))
	}
	checkAggregate(t, "sequential ids")
}

// TestCreateEscrowRejectsNonDirectCaller — I11: code-realm caller → panic
// "tavern: must be a direct wallet call"; no deal created. (The B05 shape
// for creation: a realm buyer could never fund, so creation requires an
// EOA — DESIGN §2.5.)
func TestCreateEscrowRejectsNonDirectCaller(cur realm, t *testing.T) {
	resetState()
	assertAborts(t, "tavern: must be a direct wallet call", func() {
		asCodeRealm(cur, "gno.land/r/evil/proxy")
		testing.SetOriginSend(nil)
		CreateEscrow(cross(cur), sellerAddr, arbiterAddr, testPrice, testTitle)
	})
	if DealCount() != 0 || NextID() != 1 || OpenCount() != 0 {
		t.Fatalf("rejected create changed the board: DealCount %d NextID %d OpenCount %d", DealCount(), NextID(), OpenCount())
	}
}

// TestCreateEscrowRejectsAttachedCoins — I6/I11: any non-empty OriginSend
// → panic "tavern: this call does not accept payment"; no deal created.
func TestCreateEscrowRejectsAttachedCoins(cur realm, t *testing.T) {
	resetState()
	assertAborts(t, "tavern: this call does not accept payment", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		CreateEscrow(cross(cur), sellerAddr, arbiterAddr, testPrice, testTitle)
		testing.SetOriginSend(nil)
	})
	if DealCount() != 0 || NextID() != 1 || OpenCount() != 0 {
		t.Fatalf("rejected create changed the board: DealCount %d NextID %d OpenCount %d", DealCount(), NextID(), OpenCount())
	}
}

// TestCreateEscrowRejectsInvalidAddress — I11: empty/invalid seller,
// empty/invalid arbiter → panic "tavern: invalid address"; no deal created.
func TestCreateEscrowRejectsInvalidAddress(cur realm, t *testing.T) {
	resetState()
	cases := []struct {
		seller  address
		arbiter address
	}{
		{address(""), arbiterAddr},
		{sellerAddr, address("")},
		{address(""), address("")},
		{address("not-a-valid-address"), arbiterAddr},
		{sellerAddr, address("not-a-valid-address")},
	}
	for i, c := range cases {
		assertAborts(t, "tavern: invalid address", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), c.seller, c.arbiter, testPrice, testTitle)
		})
		if DealCount() != 0 {
			t.Fatalf("case %d: rejected create changed DealCount to %d", i, DealCount())
		}
	}
}

// TestCreateEscrowRejectsDuplicateRole — I11: seller == caller (buyer),
// arbiter == caller, seller == arbiter → panic "tavern: duplicate role".
// (The deployer MAY coincide with a deal role — that is not a duplicate;
// the deployer is not a deal role at all. Tested in #40.)
func TestCreateEscrowRejectsDuplicateRole(cur realm, t *testing.T) {
	resetState()
	cases := []struct {
		caller  address
		seller  address
		arbiter address
	}{
		{buyerAddr, buyerAddr, arbiterAddr},
		{buyerAddr, sellerAddr, buyerAddr},
		{buyerAddr, sellerAddr, sellerAddr},
		{buyer2Addr, seller2Addr, seller2Addr},
	}
	for i, c := range cases {
		assertAborts(t, "tavern: duplicate role", func() {
			asUser(cur, c.caller)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), c.seller, c.arbiter, testPrice, testTitle)
		})
		if DealCount() != 0 {
			t.Fatalf("case %d: rejected create changed DealCount to %d", i, DealCount())
		}
	}
}

// TestCreateEscrowRejectsNonPositivePrice — I11: price 0 and negative →
// panic "tavern: price must be positive".
func TestCreateEscrowRejectsNonPositivePrice(cur realm, t *testing.T) {
	resetState()
	for _, p := range []int64{0, -1, -1000000} {
		assertAborts(t, "tavern: price must be positive", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), sellerAddr, arbiterAddr, p, testTitle)
		})
		if DealCount() != 0 {
			t.Fatalf("price %d: rejected create changed DealCount to %d", p, DealCount())
		}
	}
}

// TestCreateEscrowRejectsInvalidTitle — I11: empty title, 81-char title,
// title with \n, title with \r → panic "tavern: invalid title". (81 chars:
// built in the test; the boundary is 80.)
func TestCreateEscrowRejectsInvalidTitle(cur realm, t *testing.T) {
	resetState()
	titles := []string{"", repeatStr("t", 81), "line one\nline two", "line one\rline two"}
	for i, title := range titles {
		assertAborts(t, "tavern: invalid title", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), sellerAddr, arbiterAddr, testPrice, title)
		})
		if DealCount() != 0 {
			t.Fatalf("title case %d: rejected create changed DealCount to %d", i, DealCount())
		}
	}
	// Boundary titles that MUST succeed: 1 char and exactly 80 chars.
	for _, title := range []string{"x", repeatStr("t", 80)} {
		id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, title)
		if DealTitle(id) != title {
			t.Fatalf("title %q stored as %q", title, DealTitle(id))
		}
	}
}

// TestCreateEscrowMovesNoFunds — I11: realm balance unchanged by creation
// (assert via the test banker); totalPaid 0. Creation moves no money.
func TestCreateEscrowMovesNoFunds(cur realm, t *testing.T) {
	resetState()
	realmBefore := balanceOf(cur.Address())
	id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
	if got := balanceOf(cur.Address()) - realmBefore; got != 0 {
		t.Fatalf("creation moved realm balance by %d ugnot", got)
	}
	if DealTotalPaid(id) != 0 {
		t.Fatalf("totalPaid %d after creation, want 0", DealTotalPaid(id))
	}
}

// ---------------------------------------------------------------------------
// §5.1 Deposit (per deal) — tests 10–17
// ---------------------------------------------------------------------------

// TestDepositMovesToFunded — I1/I5: buyer, exact price[id] envelope → deal
// Funded, DealTotalPaid(id)==0, OpenCount unchanged. The realm credit
// (balance +price in the test-body view) is asserted via the IssueCoins
// seed in depositAs — SetOriginSend is envelope metadata only.
func TestDepositMovesToFunded(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	realmBefore := balanceOf(cur.Address())
	depositAs(cur, t, buyerAddr, id, testPrice)
	if DealState(id) != Funded {
		t.Fatalf("state %d, want Funded", DealState(id))
	}
	if DealTotalPaid(id) != 0 {
		t.Fatalf("totalPaid %d, want 0", DealTotalPaid(id))
	}
	if OpenCount() != 1 {
		t.Fatalf("OpenCount %d after Deposit, want 1 (Created→Funded stays open)", OpenCount())
	}
	if got := balanceOf(cur.Address()) - realmBefore; got != testPrice {
		t.Fatalf("realm balance +%d after Deposit, want +%d", got, testPrice)
	}
	checkDealInvariants(t, id, "after deposit")
	checkAggregate(t, "after deposit")
}

// TestDepositRejectsNonBuyer — I3: seller, arbiter, stranger → panic
// "tavern: only the buyer can deposit". Sub-case: a stranger with a WRONG
// amount still gets the role panic, not the amount panic (role before
// amount, DESIGN §2.5).
func TestDepositRejectsNonBuyer(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	for _, caller := range []address{sellerAddr, arbiterAddr, strangerAddr} {
		assertAborts(t, "tavern: only the buyer can deposit", func() {
			asUser(cur, caller)
			testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
			Deposit(cross(cur), id)
			testing.SetOriginSend(nil)
		})
	}
	assertAborts(t, "tavern: only the buyer can deposit", func() {
		asUser(cur, strangerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after rejected deposits", DealState(id))
	}
}

// TestDepositRejectsWrongValue — I6: table-driven: price-1, price+1, 0,
// maxInt64 → panic "tavern: deposit requires exactly <price> ugnot".
func TestDepositRejectsWrongValue(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	wantMsg := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice, 10) + " ugnot"
	for _, amount := range []int64{testPrice - 1, testPrice + 1, 0, maxInt64} {
		assertAborts(t, wantMsg, func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
			Deposit(cross(cur), id)
			testing.SetOriginSend(nil)
		})
	}
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after rejected deposits", DealState(id))
	}
}

// TestDepositRejectsWrongDenomOrMultiCoin — I6: envelope with a non-ugnot
// denom, and an envelope with two coins → panic (same message as #12).
func TestDepositRejectsWrongDenomOrMultiCoin(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	wantMsg := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice, 10) + " ugnot"
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "gnot", Amount: testPrice}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}, {Denom: "gnot", Amount: 1}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after rejected deposits", DealState(id))
	}
}

// TestDepositRejectsTwice — I2: second deposit (buyer, exact value) →
// panic "tavern: invalid state" (already Funded). Sub-case: a stranger's
// second deposit ALSO gets the state panic, not the role panic (state
// before role, DESIGN §2.5).
func TestDepositRejectsTwice(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, strangerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	if DealState(id) != Funded || DealTotalPaid(id) != 0 {
		t.Fatalf("state %d totalPaid %d after rejected second deposit", DealState(id), DealTotalPaid(id))
	}
}

// TestDepositRejectsUnknownDeal — I7: id 0, id −1, id == nextID, id
// nextID+100 → panic "tavern: unknown deal"; nothing changes. Sub-case:
// unknown deal with a WRONG amount still gets the unknown-deal panic
// (existence before amount, DESIGN §2.5).
func TestDepositRejectsUnknownDeal(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	_ = id
	for _, badID := range []int64{0, -1, NextID(), NextID() + 100} {
		assertAborts(t, "tavern: unknown deal", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
			Deposit(cross(cur), badID)
			testing.SetOriginSend(nil)
		})
	}
	assertAborts(t, "tavern: unknown deal", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Deposit(cross(cur), 0)
		testing.SetOriginSend(nil)
	})
	if DealState(1) != Created || DealCount() != 1 {
		t.Fatalf("unknown-deal deposits changed the board: state %d DealCount %d", DealState(1), DealCount())
	}
}

// TestDepositRejectsMsgRunCaller — I3/I6, the B05 regression test (DESIGN
// §2.7.2, §5.1 #16): a caller that is a code realm (the ephemeral MsgRun
// shape — gnokey maketx run, path gno.land/e/...) with OriginSend set to
// exactly price must be rejected. In a MsgRun the coins stay with the
// sender and never reach this realm, while OriginSend still reports them;
// crediting such a "deposit" would let Release pay the seller real money
// for a deposit that was never paid. The check under test is
// cur.Previous().IsUserCall() — NOT IsUser(), which is true for MsgRun too.
// This test must never be weakened, skipped, or "simplified" — it is the
// target of the §8.3 break-the-realm check (flip IsUserCall → this goes red).
func TestDepositRejectsMsgRunCaller(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	assertAborts(t, "tavern: deposit must be a direct wallet call", func() {
		asCodeRealm(cur, "gno.land/r/evil/proxy")
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
		Deposit(cross(cur), id)
		testing.SetOriginSend(nil)
	})
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after MsgRun deposit attempt", DealState(id))
	}
}

// TestDepositWrongDealPrice — I9, the cross-deal amount-confusion test
// (§5.1 #17): two deals with different prices; depositing deal 2's price
// into deal 1 → panic (exact-value check reads price[1], not price[2]);
// and the reverse direction. This is the test that would catch a
// global-price or wrong-deal-price bug — the target of the §8.3
// break-the-realm check (swap price[id] for price[1] in Deposit → red).
func TestDepositWrongDealPrice(cur realm, t *testing.T) {
	resetState()
	idA, idB := setupTwoDeals(cur, t)
	wantA := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice, 10) + " ugnot"
	assertAborts(t, wantA, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice2}})
		Deposit(cross(cur), idA)
		testing.SetOriginSend(nil)
	})
	wantB := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice2, 10) + " ugnot"
	assertAborts(t, wantB, func() {
		asUser(cur, buyer2Addr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
		Deposit(cross(cur), idB)
		testing.SetOriginSend(nil)
	})
	if DealState(idA) != Created || DealState(idB) != Created {
		t.Fatalf("states moved: A %d B %d", DealState(idA), DealState(idB))
	}
	// And the correct amounts still work afterwards (no poisoning).
	depositAs(cur, t, buyerAddr, idA, testPrice)
	depositAs(cur, t, buyer2Addr, idB, testPrice2)
	if DealState(idA) != Funded || DealState(idB) != Funded {
		t.Fatalf("correct deposits failed: A %d B %d", DealState(idA), DealState(idB))
	}
}

// ---------------------------------------------------------------------------
// §5.1 Release / Refund (per deal) — tests 20–29 (abort paths only)
//
// OMITTED per D-QA1 (header): #18 TestReleaseByBuyerPaysSeller, #19
// TestReleaseByArbiterPaysSeller, #25 TestRefundByArbiterPaysBuyer, #30
// TestReleasePaysOnlyItsOwnSeller. A successful Release/Refund cannot
// execute in a unit test on this toolchain (per-message banker — the
// SendCoins panics with a native Go panic revive cannot catch and
// crashes the test binary). Their assertions — seller/buyer balance
// +price exactly, terminal transition, openCount decrement, and #30's
// cross-deal money isolation — are verified ONLY by the gnodev E2E
// check (DESIGN §5.4) and the testnet smoke. The abort paths below
// ARE executable and ARE tested here.
// ---------------------------------------------------------------------------

// TestReleaseRejectsSellerOrStranger — I3: seller or stranger calling
// Release on a Funded deal → panic "tavern: only the buyer or arbiter
// can release". (Buyer and arbiter success paths are E2E-only, D-QA1.)
func TestReleaseRejectsSellerOrStranger(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	for _, caller := range []address{sellerAddr, strangerAddr} {
		assertAborts(t, "tavern: only the buyer or arbiter can release", func() {
			asUser(cur, caller)
			testing.SetOriginSend(nil)
			Release(cross(cur), id)
		})
	}
	if DealState(id) != Funded {
		t.Fatalf("state moved to %d after rejected releases", DealState(id))
	}
}

// TestReleaseRejectsBeforeFunding — I2/I5: Release in Created → panic
// "tavern: invalid state". Sub-case: a stranger calling Release on a
// Created deal ALSO gets the state panic, not the role panic (state
// before role, DESIGN §2.5).
func TestReleaseRejectsBeforeFunding(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), id)
	})
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, strangerAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), id)
	})
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after rejected releases", DealState(id))
	}
}

// TestReleaseRejectsTwice — I2, GUARD half (D-QA2): the deal is placed in
// Released by direct store write (forceTerminal — same store effect as a
// completed payout, minus SendCoins), then a second Release by the buyer
// must abort "tavern: invalid state". The TRANSITION into Released is
// E2E-only (D-QA1).
func TestReleaseRejectsTwice(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	forceTerminal(t, id, Released)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), id)
	})
	if DealState(id) != Released || DealTotalPaid(id) != testPrice {
		t.Fatalf("state %d totalPaid %d after rejected second release", DealState(id), DealTotalPaid(id))
	}
}

// TestReleaseRejectsAfterRefund — I2, GUARD half (D-QA2): the deal is
// placed in Refunded by forceTerminal, then Release must abort
// "tavern: invalid state" (the two terminal states exclude each other).
func TestReleaseRejectsAfterRefund(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	forceTerminal(t, id, Refunded)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), id)
	})
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), id)
	})
	if DealState(id) != Refunded {
		t.Fatalf("state moved to %d after rejected release-after-refund", DealState(id))
	}
}

// TestReleaseRejectsAttachedCoins — I6: Release with a non-empty
// OriginSend → panic "tavern: this call does not accept payment", deal
// stays Funded, totalPaid stays 0.
func TestReleaseRejectsAttachedCoins(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	assertAborts(t, "tavern: this call does not accept payment", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Release(cross(cur), id)
	})
	if DealState(id) != Funded || DealTotalPaid(id) != 0 {
		t.Fatalf("state %d totalPaid %d after rejected release with coins", DealState(id), DealTotalPaid(id))
	}
}

// TestReleaseRejectsUnknownDeal — I7: id 0, id −1, id == nextID → panic
// "tavern: unknown deal". Sub-case (check order, DESIGN §2.5): Release
// on an unknown deal WITH attached coins gets the envelope panic
// ("this call does not accept payment"), not the unknown-deal panic —
// envelope guards come before existence.
func TestReleaseRejectsUnknownDeal(cur realm, t *testing.T) {
	resetState()
	setupDeal(cur, t)
	for _, badID := range []int64{0, -1, NextID(), NextID() + 100} {
		assertAborts(t, "tavern: unknown deal", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			Release(cross(cur), badID)
		})
	}
	assertAborts(t, "tavern: this call does not accept payment", func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Release(cross(cur), 0)
	})
	if DealState(1) != Created || DealCount() != 1 {
		t.Fatalf("unknown-deal releases changed the board")
	}
}

// TestRefundRejectsBuyerOrSellerOrStranger — I3: buyer, seller, stranger
// calling Refund on a Funded deal → panic "tavern: only the arbiter can
// refund". (Note: the BUYER cannot refund — the deliberate asymmetry
// from v1; tested explicitly so nobody "fixes" it later. The arbiter
// success path is E2E-only, D-QA1.)
func TestRefundRejectsBuyerOrSellerOrStranger(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	for _, caller := range []address{buyerAddr, sellerAddr, strangerAddr} {
		assertAborts(t, "tavern: only the arbiter can refund", func() {
			asUser(cur, caller)
			testing.SetOriginSend(nil)
			Refund(cross(cur), id)
		})
	}
	if DealState(id) != Funded {
		t.Fatalf("state moved to %d after rejected refunds", DealState(id))
	}
}

// TestRefundRejectsBeforeFunding — I2/I5: Refund in Created → panic
// "tavern: invalid state".
func TestRefundRejectsBeforeFunding(cur realm, t *testing.T) {
	resetState()
	id := setupDeal(cur, t)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(nil)
		Refund(cross(cur), id)
	})
	if DealState(id) != Created {
		t.Fatalf("state moved to %d after rejected refund", DealState(id))
	}
}

// TestRefundRejectsTwice — I2, GUARD half (D-QA2): deal placed in
// Refunded by forceTerminal, then a second Refund by the arbiter must
// abort "tavern: invalid state".
func TestRefundRejectsTwice(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	forceTerminal(t, id, Refunded)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(nil)
		Refund(cross(cur), id)
	})
	if DealState(id) != Refunded || DealTotalPaid(id) != testPrice {
		t.Fatalf("state %d totalPaid %d after rejected second refund", DealState(id), DealTotalPaid(id))
	}
}

// TestRefundRejectsAfterRelease — I2, GUARD half (D-QA2): deal placed in
// Released by forceTerminal, then Refund must abort "tavern: invalid
// state".
func TestRefundRejectsAfterRelease(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	forceTerminal(t, id, Released)
	assertAbortsContains(t, "tavern: invalid state", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(nil)
		Refund(cross(cur), id)
	})
	if DealState(id) != Released {
		t.Fatalf("state moved to %d after rejected refund-after-release", DealState(id))
	}
}

// TestRefundRejectsAttachedCoins — I6: same shape as #23 for Refund.
func TestRefundRejectsAttachedCoins(cur realm, t *testing.T) {
	resetState()
	id := setupFunded(cur, t)
	assertAborts(t, "tavern: this call does not accept payment", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Refund(cross(cur), id)
	})
	if DealState(id) != Funded || DealTotalPaid(id) != 0 {
		t.Fatalf("state %d totalPaid %d after rejected refund with coins", DealState(id), DealTotalPaid(id))
	}
}

// TestRefundRejectsUnknownDeal — I7: same shape as #24 for Refund,
// including the envelope-before-existence sub-case.
func TestRefundRejectsUnknownDeal(cur realm, t *testing.T) {
	resetState()
	setupDeal(cur, t)
	for _, badID := range []int64{0, -1, NextID(), NextID() + 100} {
		assertAborts(t, "tavern: unknown deal", func() {
			asUser(cur, arbiterAddr)
			testing.SetOriginSend(nil)
			Refund(cross(cur), badID)
		})
	}
	assertAborts(t, "tavern: this call does not accept payment", func() {
		asUser(cur, arbiterAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1}})
		Refund(cross(cur), 0)
	})
	if DealState(1) != Created || DealCount() != 1 {
		t.Fatalf("unknown-deal refunds changed the board")
	}
}

// ---------------------------------------------------------------------------
// §5.1 Getters / listing / Render — tests 31–40
// ---------------------------------------------------------------------------

// TestGettersPanicOnUnknownDeal — I7: every per-deal getter on id 0 /
// nextID → panic "tavern: unknown deal". Getters are PLAIN functions
// (no realm crossing), so their panics are ordinary Go panics caught
// with defer/recover (mustPanicPlain) — revive() does NOT catch them
// (DESIGN §5.0).
func TestGettersPanicOnUnknownDeal(cur realm, t *testing.T) {
	resetState()
	setupDeal(cur, t)
	bad := []int64{0, -1, NextID(), NextID() + 100}
	for _, id := range bad {
		mustPanicPlain(t, "DealBuyer", func() { _ = DealBuyer(id) })
		mustPanicPlain(t, "DealSeller", func() { _ = DealSeller(id) })
		mustPanicPlain(t, "DealArbiter", func() { _ = DealArbiter(id) })
		mustPanicPlain(t, "DealPrice", func() { _ = DealPrice(id) })
		mustPanicPlain(t, "DealState", func() { _ = DealState(id) })
		mustPanicPlain(t, "DealStateName", func() { _ = DealStateName(id) })
		mustPanicPlain(t, "DealTotalPaid", func() { _ = DealTotalPaid(id) })
		mustPanicPlain(t, "DealTitle", func() { _ = DealTitle(id) })
	}
}

// mustPanicPlain fails unless fn (a PLAIN function call, no realm
// crossing) panics with EXACTLY msg. Plain-function panics are ordinary
// Go panics caught with defer/recover — revive() does NOT catch them
// (DESIGN §5.0). Used for the per-deal getters, which panic on unknown
// deals instead of returning zero values.
func mustPanicPlain(t *testing.T, what string, fn func()) {
	panicked := false
	var panicVal interface{}
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
				panicVal = r
			}
		}()
		fn()
	}()
	if !panicked {
		t.Fatalf("%s: expected panic %q, function did not panic", what, "tavern: unknown deal")
	}
	got := ""
	if s, ok := panicVal.(string); ok {
		got = s
	} else if err, ok := panicVal.(error); ok {
		got = err.Error()
	} else {
		t.Fatalf("%s: expected a string panic value, got %v (%T)", what, panicVal, panicVal)
	}
	if got != "tavern: unknown deal" {
		t.Fatalf("%s: expected panic %q, got %q", what, "tavern: unknown deal", got)
	}
}

// TestDealExistsBoundaries — I7: DealExists(0)==false, DealExists(1)==true
// after one create, DealExists(2)==false.
func TestDealExistsBoundaries(cur realm, t *testing.T) {
	resetState()
	if DealExists(0) || DealExists(1) || DealExists(-1) {
		t.Fatalf("fresh board: DealExists true for a nonexistent id")
	}
	setupDeal(cur, t)
	if !DealExists(1) {
		t.Fatalf("DealExists(1) is false after one create")
	}
	if DealExists(0) || DealExists(2) || DealExists(-1) {
		t.Fatalf("DealExists true for an id that was never created")
	}
}

// TestListOpenIDsNewestFirst — I10: create 3 deals, fund #2, release #1
// → ListOpenIDs(0, 10) returns "3,2" (newest first, no terminal deal #1,
// no duplicates). (String comparison is exact — the CSV format is the
// contract.) Deal #1 is placed in Released via forceTerminal (D-QA3 —
// the transition itself is E2E-only; the listing logic under test reads
// deal states, which forceTerminal sets exactly as Release would.)
func TestListOpenIDsNewestFirst(cur realm, t *testing.T) {
	resetState()
	id1 := setupDeal(cur, t)
	id2 := setupDeal(cur, t)
	id3 := setupDeal(cur, t)
	_ = id2
	_ = id3
	// Deposit #1 (not #2): forceTerminal requires the deal to be Funded
	// first (it models a completed Release), and #1 is the deal being
	// terminated. Fixed 2026-12-09 by Backend — the original deposited
	// #2, so forceTerminal(#1) failed its own precondition.
	depositAs(cur, t, buyerAddr, id1, testPrice)
	forceTerminal(t, id1, Released)
	if got := ListOpenIDs(0, 10); got != "3,2" {
		t.Fatalf("ListOpenIDs(0, 10) = %q, want %q", got, "3,2")
	}
	if OpenCount() != 2 {
		t.Fatalf("OpenCount %d, want 2", OpenCount())
	}
	checkAggregate(t, "list newest first")
}

// TestListOpenIDsPagination — I10/I12: 5 open deals; page (0,2) → "5,4",
// page (2,2) → "3,2", page (4,2) → "1", page (5,2) → "".
func TestListOpenIDsPagination(cur realm, t *testing.T) {
	resetState()
	for i := 0; i < 5; i++ {
		setupDeal(cur, t)
	}
	cases := []struct {
		offset int64
		limit  int64
		want   string
	}{
		{0, 2, "5,4"},
		{2, 2, "3,2"},
		{4, 2, "1"},
		{5, 2, ""},
		{100, 2, ""},
		{0, 50, "5,4,3,2,1"},
		{0, 1, "5"},
	}
	for _, c := range cases {
		if got := ListOpenIDs(c.offset, c.limit); got != c.want {
			t.Fatalf("ListOpenIDs(%d, %d) = %q, want %q", c.offset, c.limit, got, c.want)
		}
	}
}

// TestListOpenIDsRejectsBadLimitOffset — I12: limit 0, limit 51 → panic
// "tavern: invalid limit"; offset −1 → panic "tavern: invalid offset".
// Limit 1 and 50 succeed.
func TestListOpenIDsRejectsBadLimitOffset(cur realm, t *testing.T) {
	resetState()
	setupDeal(cur, t)
	for _, limit := range []int64{0, -1, 51, 100} {
		assertAbortsPlain(t, "tavern: invalid limit", func() { _ = ListOpenIDs(0, limit) })
	}
	assertAbortsPlain(t, "tavern: invalid offset", func() { _ = ListOpenIDs(-1, 10) })
	assertAbortsPlain(t, "tavern: invalid offset", func() { _ = ListOpenIDs(-100, 10) })
	// Limit 1 and 50 succeed (plain calls, must not panic).
	getterMustNotPanic(t, "ListOpenIDs(0, 1)", func() { _ = ListOpenIDs(0, 1) })
	getterMustNotPanic(t, "ListOpenIDs(0, 50)", func() { _ = ListOpenIDs(0, 50) })
}

// assertAbortsPlain fails unless fn (a PLAIN function call, no realm
// crossing) panics with EXACTLY msg. ListOpenIDs is a plain function, so
// its panics are ordinary Go panics — revive() does NOT catch them.
func assertAbortsPlain(t *testing.T, msg string, fn func()) {
	panicked := false
	var panicVal interface{}
	func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
				panicVal = r
			}
		}()
		fn()
	}()
	if !panicked {
		t.Fatalf("expected panic %q, function did not panic", msg)
	}
	got := ""
	if s, ok := panicVal.(string); ok {
		got = s
	} else if err, ok := panicVal.(error); ok {
		got = err.Error()
	} else {
		t.Fatalf("expected a string panic value, got %v (%T)", panicVal, panicVal)
	}
	if got != msg {
		t.Fatalf("expected panic %q, got %q", msg, got)
	}
}

// TestListOpenIDsEmptyBoard — I10/I12: fresh board → ""; OpenCount()==0.
func TestListOpenIDsEmptyBoard(cur realm, t *testing.T) {
	resetState()
	if got := ListOpenIDs(0, 10); got != "" {
		t.Fatalf("fresh board ListOpenIDs(0, 10) = %q, want empty", got)
	}
	if OpenCount() != 0 {
		t.Fatalf("fresh board OpenCount %d, want 0", OpenCount())
	}
	if DealCount() != 0 || NextID() != 1 {
		t.Fatalf("fresh board DealCount %d NextID %d, want 0/1", DealCount(), NextID())
	}
}

// TestOpenCountTracksLifecycle — I10, EXECUTABLE PREFIX ONLY (D-QA4):
// create ×2 (OpenCount 2) → deposit one (still 2). The release/refund
// decrement half cannot run in unit tests (a successful Release/Refund
// cannot execute — D-QA1) and is E2E-only; asserting it after
// forceTerminal would test QA's own helper, not the realm.
func TestOpenCountTracksLifecycle(cur realm, t *testing.T) {
	resetState()
	id1 := setupDeal(cur, t)
	id2 := setupDeal(cur, t)
	_ = id2
	if OpenCount() != 2 {
		t.Fatalf("OpenCount %d after 2 creates, want 2", OpenCount())
	}
	depositAs(cur, t, buyerAddr, id1, testPrice)
	if OpenCount() != 2 {
		t.Fatalf("OpenCount %d after Deposit, want 2 (Created→Funded stays open)", OpenCount())
	}
	if DealState(id1) != Funded || DealState(id2) != Created {
		t.Fatalf("states wrong: %d %d", DealState(id1), DealState(id2))
	}
	checkAggregate(t, "open count lifecycle")
}

// TestRenderShowsBoard — I12: Render("") contains the title, counts, and
// the open deals' titles/prices/state names; never panics on an empty
// board. Render("deal/1") shows deal 1's detail; Render("deal/99") and
// Render("nonsense") render without panic (board home / "no such tab").
func TestRenderShowsBoard(cur realm, t *testing.T) {
	resetState()
	empty := renderMustNotPanic(t, "")
	if !strings.Contains(empty, "Tavern Tab") {
		t.Fatalf("empty-board Render missing title: %q", empty)
	}
	id := setupDeal(cur, t)
	depositAs(cur, t, buyerAddr, id, testPrice)
	board := renderMustNotPanic(t, "")
	for _, want := range []string{"Tavern Tab", testTitle, "Funded"} {
		if !strings.Contains(board, want) {
			t.Fatalf("board Render missing %q: %q", want, board)
		}
	}
	detail := renderMustNotPanic(t, "deal/1")
	for _, want := range []string{testTitle, "Funded"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("deal Render missing %q: %q", want, detail)
		}
	}
	missing := renderMustNotPanic(t, "deal/99")
	if !strings.Contains(strings.ToLower(missing), "no such tab") {
		t.Fatalf("Render(deal/99) should say no such tab: %q", missing)
	}
	home := renderMustNotPanic(t, "nonsense")
	if !strings.Contains(home, "Tavern Tab") {
		t.Fatalf("Render(nonsense) should fall back to the board home: %q", home)
	}
}

// TestRenderEscapesTitle — I12 / DESIGN §2.6: deal titled "a|b [c]"
// renders with the pipe escaped and no raw table break; Render("") still
// contains the deal.
func TestRenderEscapesTitle(cur realm, t *testing.T) {
	resetState()
	id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, "a|b [c]")
	_ = id
	board := renderMustNotPanic(t, "")
	if !strings.Contains(board, "a\\|b") {
		t.Fatalf("Render did not escape the pipe in the title: %q", board)
	}
	if strings.Contains(board, "a|b [c]") {
		t.Fatalf("Render contains the raw unescaped title: %q", board)
	}
}

// TestDeployerHasNoPowers — I3: deployer (as a stranger to a deal) calling
// Deposit/Release/Refund on it → the role panics, not a success. The
// deployer is not a superuser. Each assertion uses a deal in the state
// where the role check is reached (Deposit needs Created, Release/Refund
// need Funded — state is checked before role, DESIGN §2.5, so a wrong
// state would panic "invalid state" instead). Sub-case: the deployer CAN
// create a deal like any other wallet (creation is open, not a power) —
// and becomes that deal's buyer.
func TestDeployerHasNoPowers(cur realm, t *testing.T) {
	resetState()
	createdID := setupDeal(cur, t)
	assertAborts(t, "tavern: only the buyer can deposit", func() {
		asUser(cur, deployerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}})
		Deposit(cross(cur), createdID)
		testing.SetOriginSend(nil)
	})
	fundedID := setupFunded(cur, t)
	assertAborts(t, "tavern: only the buyer or arbiter can release", func() {
		asUser(cur, deployerAddr)
		testing.SetOriginSend(nil)
		Release(cross(cur), fundedID)
	})
	assertAborts(t, "tavern: only the arbiter can refund", func() {
		asUser(cur, deployerAddr)
		testing.SetOriginSend(nil)
		Refund(cross(cur), fundedID)
	})
	if DealState(createdID) != Created || DealState(fundedID) != Funded {
		t.Fatalf("states moved after deployer rejections: %d %d", DealState(createdID), DealState(fundedID))
	}
	// But the deployer CAN create a deal — creation is open to any EOA.
	own := createAs(cur, t, deployerAddr, sellerAddr, arbiterAddr, testPrice, testTitle)
	if DealBuyer(own) != deployerAddr {
		t.Fatalf("deployer-created deal buyer %s, want deployer %s", DealBuyer(own), deployerAddr)
	}
}

// ---------------------------------------------------------------------------
// EXTRA — beyond the §5.1 numbered list (I9 read/creation isolation)
// ---------------------------------------------------------------------------

// TestCreateEscrowSecondDealIndependent — EXTRA (I9): creating deal 2
// leaves deal 1 byte-identical (all 8 fields) and the aggregate intact.
func TestCreateEscrowSecondDealIndependent(cur realm, t *testing.T) {
	resetState()
	id1 := setupDeal(cur, t)
	snap := snapshotDeal(id1)
	id2 := createAs(cur, t, buyer2Addr, seller2Addr, arbiter2Addr, testPrice2, testTitle2)
	_ = id2
	assertDealUnchanged(t, id1, snap, "after creating deal 2")
	checkAggregate(t, "after creating deal 2")
}

// TestGettersReadOnlyTheirOwnDeal — EXTRA (I9): two deals with different
// parties/prices/titles; every per-deal getter returns its own deal's
// values and never the other deal's.
func TestGettersReadOnlyTheirOwnDeal(cur realm, t *testing.T) {
	resetState()
	idA, idB := setupTwoDeals(cur, t)
	if DealBuyer(idA) == DealBuyer(idB) || DealSeller(idA) == DealSeller(idB) || DealArbiter(idA) == DealArbiter(idB) {
		t.Fatalf("getter collision: A buyer/seller/arbiter %s/%s/%s, B %s/%s/%s", DealBuyer(idA), DealSeller(idA), DealArbiter(idA), DealBuyer(idB), DealSeller(idB), DealArbiter(idB))
	}
	if DealPrice(idA) == DealPrice(idB) || DealTitle(idA) == DealTitle(idB) {
		t.Fatalf("getter collision: prices %d/%d titles %q/%q", DealPrice(idA), DealPrice(idB), DealTitle(idA), DealTitle(idB))
	}
	if DealState(idA) != Created || DealState(idB) != Created {
		t.Fatalf("states wrong: %d %d", DealState(idA), DealState(idB))
	}
}

// TestRenderNeverPanicsOnWeirdPaths — EXTRA (I12): Render must never panic
// on any path, including malformed deal paths.
func TestRenderNeverPanicsOnWeirdPaths(cur realm, t *testing.T) {
	resetState()
	setupDeal(cur, t)
	for _, path := range []string{"", "deal/1", "deal/abc", "deal/-1", "deal/0", "/", "DEAL/1", "deal/1/extra", "deal/9999999999999999999"} {
		_ = renderMustNotPanic(t, path)
	}
}

// ---------------------------------------------------------------------------
// §5.2 Table-driven edge values (replaces fuzz — §5.0)
// ---------------------------------------------------------------------------

// TestDepositAmountTable — I6: success iff amount == price[id] (and denom
// ugnot, single coin); panic otherwise. Run per deal id (two deals,
// different prices) so the table also covers #17's shape. Each row starts
// from a fresh Created deal (reset + setup) — a successful Deposit moves
// the deal to Funded and the next row needs a fresh deal.
func TestDepositAmountTable(cur realm, t *testing.T) {
	amounts := []int64{0, 1, testPrice - 1, testPrice, testPrice + 1, maxInt64}
	for _, id := range []int64{1, 2} {
		var price int64
		if id == 1 {
			price = testPrice
		} else {
			price = testPrice2
		}
		wantMsg := "tavern: deposit requires exactly " + strconv.FormatInt(price, 10) + " ugnot"
		for _, amount := range amounts {
			resetState()
			var deal int64
			if id == 1 {
				deal = setupDeal(cur, t)
			} else {
				_, deal = setupTwoDeals(cur, t)
			}
			if amount == price {
				depositAs(cur, t, DealBuyer(deal), deal, amount)
				if DealState(deal) != Funded {
					t.Fatalf("deal %d: exact amount %d did not fund the deal (state %d)", deal, amount, DealState(deal))
				}
			} else {
				assertAborts(t, wantMsg, func() {
					asUser(cur, DealBuyer(deal))
					testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: amount}})
					Deposit(cross(cur), deal)
					testing.SetOriginSend(nil)
				})
				if DealState(deal) != Created {
					t.Fatalf("deal %d: amount %d moved state to %d", deal, amount, DealState(deal))
				}
			}
		}
	}
	// Envelope-shape rows (wrong denom, two coins, empty envelope) on deal 1.
	resetState()
	deal := setupDeal(cur, t)
	wantMsg := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice, 10) + " ugnot"
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "gnot", Amount: testPrice}})
		Deposit(cross(cur), deal)
		testing.SetOriginSend(nil)
	})
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: testPrice}, {Denom: "gnot", Amount: 1}})
		Deposit(cross(cur), deal)
		testing.SetOriginSend(nil)
	})
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{})
		Deposit(cross(cur), deal)
		testing.SetOriginSend(nil)
	})
	if DealState(deal) != Created {
		t.Fatalf("state moved to %d after envelope-shape rejections", DealState(deal))
	}
}

// TestCreatePriceTable — I11: success iff price > 0. (price 1 and
// maxInt64 both succeed — creation moves no funds, so any positive price
// is a valid tab.)
func TestCreatePriceTable(cur realm, t *testing.T) {
	for _, price := range []int64{1, testPrice, maxInt64} {
		resetState()
		id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, price, testTitle)
		if DealPrice(id) != price {
			t.Fatalf("price %d stored as %d", price, DealPrice(id))
		}
	}
	for _, price := range []int64{0, -1} {
		resetState()
		assertAborts(t, "tavern: price must be positive", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), sellerAddr, arbiterAddr, price, testTitle)
		})
		if DealCount() != 0 {
			t.Fatalf("price %d: rejected create changed DealCount to %d", price, DealCount())
		}
	}
}

// TestTitleLengthTable — I11: titles of length {0, 1, 80, 81}: success
// iff 1 ≤ len ≤ 80. (ASCII only — see header [VERIFY] (k) for the
// bytes-vs-chars note.)
func TestTitleLengthTable(cur realm, t *testing.T) {
	for _, n := range []int{1, 80} {
		resetState()
		title := repeatStr("t", n)
		id := createAs(cur, t, buyerAddr, sellerAddr, arbiterAddr, testPrice, title)
		if DealTitle(id) != title {
			t.Fatalf("title len %d stored as %q", n, DealTitle(id))
		}
	}
	for _, n := range []int{0, 81, 200} {
		resetState()
		title := repeatStr("t", n)
		assertAborts(t, "tavern: invalid title", func() {
			asUser(cur, buyerAddr)
			testing.SetOriginSend(nil)
			CreateEscrow(cross(cur), sellerAddr, arbiterAddr, testPrice, title)
		})
		if DealCount() != 0 {
			t.Fatalf("title len %d: rejected create changed DealCount to %d", n, DealCount())
		}
	}
}

// ---------------------------------------------------------------------------
// §5.3 Invariant / sequence tests (replaces Foundry invariants — §5.0)
// ---------------------------------------------------------------------------

// TestAllTwoCallSequences — every ordered pair from
// {Deposit, Release, Refund} x {buyer, seller, arbiter, stranger} (12 x 12
// = 144 sequences), each from a fresh Created deal, asserting after each
// call: I1 (totalPaid bounds), I5 (roles/price/title immutable), I8/I10
// (aggregate), and the per-step balance oracle (no step moves funds — see
// assertStepBalances; would-succeed payout steps are SKIPPED — see
// tryCall — their execution is verified ONLY by the gnodev end-to-end
// check, §5.4).
func TestAllTwoCallSequences(cur realm, t *testing.T) {
	resetState() // populates the actor addresses used below.
	fns := []string{"Deposit", "Release", "Refund"}
	callers := []address{buyerAddr, sellerAddr, arbiterAddr, strangerAddr}
	for _, fn1 := range fns {
		for _, c1 := range callers {
			for _, fn2 := range fns {
				for _, c2 := range callers {
					runSequence(cur, t, []seqCall{{fn1, c1}, {fn2, c2}})
				}
			}
		}
	}
}

// TestCrossDealTwoSequences — the I9 test (new in v2): two deals A and B
// (different buyers/sellers/arbiters/prices); every ordered pair of
// (function × caller × deal) at depth 2, asserting after each call: the
// untouched deal is byte-identical (I9), both deals' invariants hold
// (I1/I2/I5), the aggregate holds (I8/I10), and no step moves funds.
// Caller set (pruning rule, D-QA5): {buyerA, buyerB, arbiterA, arbiterB,
// stranger} — sellers are role-equivalent to stranger for every money
// function, so they would only duplicate stranger outcomes. 5 callers ×
// 3 functions × 2 deals = 30 atoms, 900 ordered pairs.
func TestCrossDealTwoSequences(cur realm, t *testing.T) {
	resetState() // populates the actor addresses used below.
	fns := []string{"Deposit", "Release", "Refund"}
	callers := []address{buyerAddr, buyer2Addr, arbiterAddr, arbiter2Addr, strangerAddr}
	dealIdx := []int64{1, 2}
	for _, fn1 := range fns {
		for _, c1 := range callers {
			for _, d1 := range dealIdx {
				for _, fn2 := range fns {
					for _, c2 := range callers {
						for _, d2 := range dealIdx {
							runCrossSequence(cur, t, []xseqCall{{fn1, c1, d1}, {fn2, c2, d2}})
						}
					}
				}
			}
		}
	}
}

// TestAllThreeCallSequences — same as the two-call enumeration, depth 3:
// the full 12^3 = 1728-sequence cross product on one deal. DESIGN §5.3
// says the full cross product is small enough to enumerate and it strictly
// covers the restricted set named there (deposit→release→*,
// deposit→refund→*, double-call cases). If the first run shows it is too
// slow, prune to distinct-function sequences x the two interesting callers
// per function and record the pruning rule here.
func TestAllThreeCallSequences(cur realm, t *testing.T) {
	resetState() // populates the actor addresses used below.
	fns := []string{"Deposit", "Release", "Refund"}
	callers := []address{buyerAddr, sellerAddr, arbiterAddr, strangerAddr}
	for _, fn1 := range fns {
		for _, c1 := range callers {
			for _, fn2 := range fns {
				for _, c2 := range callers {
					for _, fn3 := range fns {
						for _, c3 := range callers {
							runSequence(cur, t, []seqCall{{fn1, c1}, {fn2, c2}, {fn3, c3}})
						}
					}
				}
			}
		}
	}
}

// TestStrayCoinsDoNotChangeState — I1 (stray-tolerant form, aggregate) +
// I6 + I8: stray ugnot bank-transferred to the realm address WITHOUT any
// realm call must change nothing — no deal's state changes, all totalPaid
// stay 0, DealCount/OpenCount unchanged, a deposit of exactly the stray
// amount still fails (stray coins never count toward any price), and a
// later exact-price deposit still works. The Release half — Release pays
// exactly price[id] and the stray dust stays in the realm — cannot run
// here: a successful Release cannot execute in a unit test (D-QA1). It
// rests ONLY on the gnodev end-to-end check (§5.4).
func TestStrayCoinsDoNotChangeState(cur realm, t *testing.T) {
	resetState()
	idA, idB := setupTwoDeals(cur, t)
	realmBefore := balanceOf(cur.Address())
	const stray int64 = 12345
	testing.IssueCoins(cur.Address(), chain.Coins{{Denom: "ugnot", Amount: stray}})
	if DealState(idA) != Created || DealState(idB) != Created {
		t.Fatalf("stray coins changed states to %d / %d", DealState(idA), DealState(idB))
	}
	if DealTotalPaid(idA) != 0 || DealTotalPaid(idB) != 0 {
		t.Fatalf("stray coins changed totalPaid to %d / %d", DealTotalPaid(idA), DealTotalPaid(idB))
	}
	if DealCount() != 2 || OpenCount() != 2 {
		t.Fatalf("stray coins changed counts: DealCount %d OpenCount %d", DealCount(), OpenCount())
	}
	if got := balanceOf(cur.Address()) - realmBefore; got != stray {
		t.Fatalf("expected realm balance +%d from stray transfer, got +%d", stray, got)
	}
	// The stray amount itself is not a valid deposit for either deal.
	wantMsg := "tavern: deposit requires exactly " + strconv.FormatInt(testPrice, 10) + " ugnot"
	assertAborts(t, wantMsg, func() {
		asUser(cur, buyerAddr)
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: stray}})
		Deposit(cross(cur), idA)
		testing.SetOriginSend(nil)
	})
	if DealState(idA) != Created {
		t.Fatalf("state moved to %d after rejected stray-amount Deposit", DealState(idA))
	}
	// A real exact-price deposit still works with the stray dust present.
	// NOTE: no realm-balance assertion after this Deposit — v1 probe P4
	// (2026-12-09) showed a Deposit crossing call wipes pre-existing
	// test-body realm funds (stray 12345 vanished; realm read exactly
	// price after Deposit + IssueCoins), a harness artifact, not realm
	// behaviour. The deposit-credit itself is proven by
	// TestDepositMovesToFunded.
	depositAs(cur, t, buyerAddr, idA, testPrice)
	if DealState(idA) != Funded || DealState(idB) != Created {
		t.Fatalf("expected states Funded/Created after real Deposit, got %d/%d", DealState(idA), DealState(idB))
	}
	checkDealInvariants(t, idA, "after stray-coins flow")
	checkDealInvariants(t, idB, "after stray-coins flow")
	checkAggregate(t, "after stray-coins flow")
}
