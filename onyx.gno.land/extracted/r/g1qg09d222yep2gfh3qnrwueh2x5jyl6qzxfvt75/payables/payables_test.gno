// Tests for the payables realm. They port the 27 Solidity test scenarios
// of the Aevum PayablesAgent conceptually (invoice lifecycle, agent
// cap/expiry/revoke, double-pay and cancel guards, zero-amount and
// zero-address guards) plus Gno-specific deposit/withdraw tests.
//
// The Gno test runtime fixes the block time at unix 1234567890, so
// "future" dates are now+86400 and "past" dates are now-3600. The test
// bank starts empty: a Deposit only credits the tracked map, so tests
// that expect coins to actually move also fund the realm bank with
// testing.IssueCoins, which mirrors the real send envelope crediting the
// realm on chain.
//
// Two structural notes, both learned from the test runtime:
//   - Tests in one file share the realm state (they run sequentially
//     against the same store), so every assertion here is relative — a
//     test records the balance or count before it acts and asserts the
//     delta — and the "never authorized" cases use a stranger address no
//     other test authorizes. Nothing here depends on running first or on
//     an absolute invoice id, balance, or allowance.
//   - The exported crossing functions derive their caller from the
//     calling frame, and the test runtime only treats a call made
//     straight from the test function as a user/origin call. So the
//     exported Deposit/Withdraw (which guard on the caller) are tested
//     only by direct calls from the test function, while the funding
//     setup and the logic tests call the internal helpers (which take
//     the caller as an explicit argument) directly.
package payables

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

// Test actors. Payer is the deployer key; payee, agent and stranger are
// real g1 addresses generated for these tests (never funded on a live
// network). Stranger is never authorized anywhere, so it is the address
// the "never authorized" tests use. payer2 and payer3 are fresh payers
// used only by the two "insufficient" tests, so those tests see a known
// small balance instead of the shared payer's accumulated deposits.
var (
	payer    = address("g1qg09d222yep2gfh3qnrwueh2x5jyl6qzxfvt75")
	payee    = address("g18w4jvfhfjet8au8exrh36dea2t5w066n4f9l98")
	agent    = address("g1c42aqyqn9j6vgntfayrqgwhvm5pesy0kj7s07m")
	stranger = address("g17x9xje50elrhvdy2ct7pzaffqauxsryjquvm5x")
	payer2   = address("g15c6lajzgu3a457l2dx4g0jzl4mukn2uz3qfvsy")
	payer3   = address("g12xq98x7vyll6u08675xkp8g57tu9kh9lz0rykm")
)

func now() int64 { return time.Now().Unix() }
func future() int64 {
	return now() + 86400
}
func past() int64 { return now() - 3600 }

// expectFail runs f and fails the test if f neither panics nor aborts.
// A failure inside a plain (same-realm) helper is a panic, caught by
// recover; a failure inside an exported crossing function is an abort
// (the panic crosses the realm boundary back to the caller), caught by
// revive. Both are wrapped here so a test does not need to know which
// kind of call it is making.
func expectFail(t *testing.T, name string, f func()) {
	panicked := false
	aborted := revive(func() {
		defer func() {
			if r := recover(); r != nil {
				panicked = true
			}
		}()
		f()
	})
	if aborted == nil && !panicked {
		t.Errorf("expected panic or abort: %s", name)
	}
}

// fundPayer deposits amount ugnot for the payer: map credit via the
// internal deposit helper, bank credit via IssueCoins (mirroring the
// real send envelope). It returns the payer's tracked balance.
func fundPayer(cur realm, amount int64) int64 {
	bal := deposit(payer, chain.NewCoins(chain.NewCoin(Denom, amount)))
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin(Denom, amount)))
	return bal
}

// createFundedInvoice creates an invoice and deposits enough for it.
func createFundedInvoice(cur realm, amount int64) int {
	fundPayer(cur, amount)
	return createInvoice(payer, payee, amount, "test invoice", future())
}

// bankBalance reads an address's ugnot on the test bank.
func bankBalance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// ------------------------------------------------------------------
// CreateInvoice
// ------------------------------------------------------------------

func TestCreateInvoiceStoresFields(cur realm, t *testing.T) {
	id := createInvoice(payer, payee, 500000, "API credits", future())
	inv := GetInvoice(id)
	if inv.Payer != payer {
		t.Errorf("payer mismatch: got %s", inv.Payer.String())
	}
	if inv.Payee != payee {
		t.Errorf("payee mismatch: got %s", inv.Payee.String())
	}
	if inv.Amount != 500000 {
		t.Errorf("amount mismatch: got %d", inv.Amount)
	}
	if inv.Memo != "API credits" {
		t.Errorf("memo mismatch: got %q", inv.Memo)
	}
	if inv.DueDate != future() {
		t.Errorf("due date mismatch: got %d", inv.DueDate)
	}
	if inv.Status != StatusCreated {
		t.Errorf("status mismatch: got %d, want Created", inv.Status)
	}
	if inv.CreatedAt != now() {
		t.Errorf("createdAt mismatch: got %d, want %d", inv.CreatedAt, now())
	}
}

func TestCreateInvoiceZeroAmountPanics(cur realm, t *testing.T) {
	expectFail(t, "zero amount", func() {
		createInvoice(payer, payee, 0, "zero", future())
	})
}

func TestCreateInvoiceZeroPayerPanics(cur realm, t *testing.T) {
	expectFail(t, "zero payer", func() {
		createInvoice("", payee, 100, "zero payer", future())
	})
}

func TestCreateInvoiceZeroPayeePanics(cur realm, t *testing.T) {
	expectFail(t, "zero payee", func() {
		createInvoice(payer, "", 100, "zero payee", future())
	})
}

func TestCreateInvoicePastDueDatePanics(cur realm, t *testing.T) {
	expectFail(t, "past due date", func() {
		createInvoice(payer, payee, 100, "late", past())
	})
}

func TestGetInvoiceMissingPanics(cur realm, t *testing.T) {
	expectFail(t, "missing invoice", func() { GetInvoice(1000000) })
	expectFail(t, "negative invoice id", func() { GetInvoice(-1) })
}

// ------------------------------------------------------------------
// Deposits and withdrawals
// ------------------------------------------------------------------

func TestDepositCreditsBalance(cur realm, t *testing.T) {
	before := DepositBalance(payer)
	beforeBank := RealmBalance()
	bal := fundPayer(cur, 2500000)
	if bal != before+2500000 {
		t.Errorf("deposit returned %d, want %d", bal, before+2500000)
	}
	if DepositBalance(payer) != before+2500000 {
		t.Errorf("DepositBalance %d, want %d", DepositBalance(payer), before+2500000)
	}
	if RealmBalance() != beforeBank+2500000 {
		t.Errorf("RealmBalance %d, want %d", RealmBalance(), beforeBank+2500000)
	}
	// A second deposit accumulates.
	bal = fundPayer(cur, 500000)
	if bal != before+3000000 {
		t.Errorf("second deposit returned %d, want %d", bal, before+3000000)
	}
}

func TestDepositZeroPanics(cur realm, t *testing.T) {
	expectFail(t, "zero deposit", func() {
		deposit(payer, chain.Coins{})
	})
}

func TestDepositOtherDenomPanics(cur realm, t *testing.T) {
	expectFail(t, "non-ugnot deposit", func() {
		deposit(payer, chain.NewCoins(chain.NewCoin("uatom", 100)))
	})
}

// TestDepositExportedDirectCall verifies the exported Deposit plumbing:
// called straight from the test function as the payer, with a send
// envelope, it credits that payer's balance. (The guard only passes on
// a direct call, so this is deliberately not routed through a helper.)
func TestDepositExportedDirectCall(cur realm, t *testing.T) {
	before := DepositBalance(payer)
	testing.SetOriginCaller(payer)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 7000)))
	bal := Deposit(cross(cur))
	if bal != before+7000 {
		t.Errorf("exported Deposit returned %d, want %d", bal, before+7000)
	}
	if DepositBalance(payer) != before+7000 {
		t.Errorf("DepositBalance %d, want %d", DepositBalance(payer), before+7000)
	}
}

func TestWithdrawReturnsFunds(cur realm, t *testing.T) {
	before := fundPayer(cur, 1000000)
	beforeBank := RealmBalance()
	beforePayerBank := bankBalance(payer)
	remaining := withdraw(cur, payer, 400000)
	if remaining != before-400000 {
		t.Errorf("withdraw returned %d, want %d", remaining, before-400000)
	}
	if DepositBalance(payer) != before-400000 {
		t.Errorf("DepositBalance %d, want %d", DepositBalance(payer), before-400000)
	}
	if RealmBalance() != beforeBank-400000 {
		t.Errorf("RealmBalance %d, want %d", RealmBalance(), beforeBank-400000)
	}
	// The withdrawn coins reached the payer's bank balance.
	if bankBalance(payer) != beforePayerBank+400000 {
		t.Errorf("payer bank balance %d, want %d", bankBalance(payer), beforePayerBank+400000)
	}
}

func TestWithdrawOverBalancePanics(cur realm, t *testing.T) {
	fundPayer(cur, 1000)
	expectFail(t, "withdraw over balance", func() { withdraw(cur, payer, 100000000) })
}

func TestWithdrawZeroPanics(cur realm, t *testing.T) {
	fundPayer(cur, 1000)
	expectFail(t, "withdraw zero", func() { withdraw(cur, payer, 0) })
}

func TestWithdrawByNonDepositorPanics(cur realm, t *testing.T) {
	fundPayer(cur, 1000)
	expectFail(t, "withdraw by non-depositor", func() { withdraw(cur, stranger, 100) })
}

// TestWithdrawExportedDirectCall verifies the exported Withdraw plumbing:
// called straight from the test function as the payer, it returns the
// coins to that payer.
func TestWithdrawExportedDirectCall(cur realm, t *testing.T) {
	before := fundPayer(cur, 900000)
	beforePayerBank := bankBalance(payer)
	testing.SetOriginCaller(payer)
	remaining := Withdraw(cross(cur), 300000)
	if remaining != before-300000 {
		t.Errorf("exported Withdraw returned %d, want %d", remaining, before-300000)
	}
	if bankBalance(payer) != beforePayerBank+300000 {
		t.Errorf("payer bank balance %d, want %d", bankBalance(payer), beforePayerBank+300000)
	}
}

// ------------------------------------------------------------------
// PayInvoice (direct)
// ------------------------------------------------------------------

func TestPayInvoiceMovesFunds(cur realm, t *testing.T) {
	beforeDeposit := DepositBalance(payer)
	beforeBank := RealmBalance()
	beforePayeeBank := bankBalance(payee)
	id := createFundedInvoice(cur, 500000)
	testing.SetOriginCaller(payer)
	PayInvoice(cross(cur), id)
	inv := GetInvoice(id)
	if inv.Status != StatusPaid {
		t.Errorf("status %d, want Paid", inv.Status)
	}
	if DepositBalance(payer) != beforeDeposit {
		t.Errorf("payer deposit %d, want %d (funded then fully paid)", DepositBalance(payer), beforeDeposit)
	}
	if RealmBalance() != beforeBank {
		t.Errorf("realm balance %d, want %d", RealmBalance(), beforeBank)
	}
	if bankBalance(payee) != beforePayeeBank+500000 {
		t.Errorf("payee bank balance %d, want %d", bankBalance(payee), beforePayeeBank+500000)
	}
}

func TestPayInvoiceDoublePayPanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payer)
	PayInvoice(cross(cur), id)
	expectFail(t, "double pay", func() { PayInvoice(cross(cur), id) })
}

func TestPayInvoiceByNonPayerPanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(agent)
	expectFail(t, "pay by non-payer", func() { PayInvoice(cross(cur), id) })
}

func TestPayInvoiceInsufficientDepositPanics(cur realm, t *testing.T) {
	// payer2 is fresh: fund only 100, invoice asks 500. The map check
	// fails before any coin moves.
	before := DepositBalance(payer2)
	deposit(payer2, chain.NewCoins(chain.NewCoin(Denom, 100)))
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin(Denom, 100)))
	id := createInvoice(payer2, payee, 500, "too big", future())
	testing.SetOriginCaller(payer2)
	expectFail(t, "insufficient deposit", func() { PayInvoice(cross(cur), id) })
	// The failed payment left the invoice unpaid and the deposit intact.
	if GetInvoice(id).Status != StatusCreated {
		t.Errorf("invoice status changed after failed payment")
	}
	if DepositBalance(payer2) != before+100 {
		t.Errorf("deposit changed after failed payment: %d", DepositBalance(payer2))
	}
}

func TestPayInvoiceInsufficientBankPanics(cur realm, t *testing.T) {
	// payer3's map balance is set above the whole realm bank balance,
	// and the bank is deliberately not funded for it, so the coin send
	// must fail and the whole payment must revert, leaving the invoice
	// unpaid and the deposit intact.
	before := DepositBalance(payer3)
	bankBefore := RealmBalance()
	amount := bankBefore + 1000000
	deposit(payer3, chain.NewCoins(chain.NewCoin(Denom, amount)))
	id := createInvoice(payer3, payee, amount, "unfunded bank", future())
	testing.SetOriginCaller(payer3)
	expectFail(t, "insufficient bank", func() { PayInvoice(cross(cur), id) })
	if GetInvoice(id).Status != StatusCreated {
		t.Errorf("invoice status changed after failed payment")
	}
	if DepositBalance(payer3) != before+amount {
		t.Errorf("deposit changed after failed payment: %d", DepositBalance(payer3))
	}
}

// ------------------------------------------------------------------
// CancelInvoice
// ------------------------------------------------------------------

func TestCancelInvoiceByPayee(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payee)
	CancelInvoice(cross(cur), id)
	if GetInvoice(id).Status != StatusCancelled {
		t.Errorf("status %d, want Cancelled", GetInvoice(id).Status)
	}
}

func TestCancelInvoiceByNonPayeePanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payer)
	expectFail(t, "cancel by non-payee", func() { CancelInvoice(cross(cur), id) })
}

func TestCancelPaidInvoicePanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payer)
	PayInvoice(cross(cur), id)
	testing.SetOriginCaller(payee)
	expectFail(t, "cancel paid invoice", func() { CancelInvoice(cross(cur), id) })
}

func TestPayCancelledInvoicePanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payee)
	CancelInvoice(cross(cur), id)
	testing.SetOriginCaller(payer)
	expectFail(t, "pay cancelled invoice", func() { PayInvoice(cross(cur), id) })
}

// ------------------------------------------------------------------
// Agent allowances
// ------------------------------------------------------------------

func TestAuthorizeAgentStoresAllowance(cur realm, t *testing.T) {
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 1000000, future())
	allow := GetAgentAllowance(payer, agent)
	if !allow.Active {
		t.Errorf("allowance not active")
	}
	if allow.Cap != 1000000 || allow.Spent != 0 || allow.Expiry != future() {
		t.Errorf("allowance fields wrong: %+v", allow)
	}
	if AgentRemaining(payer, agent) != 1000000 {
		t.Errorf("remaining %d, want 1000000", AgentRemaining(payer, agent))
	}
}

func TestAuthorizeAgentZeroAgentPanics(cur realm, t *testing.T) {
	expectFail(t, "zero agent", func() { authorizeAgent(payer, "", 100, future()) })
}

func TestAuthorizeAgentZeroCapPanics(cur realm, t *testing.T) {
	expectFail(t, "zero cap", func() { authorizeAgent(payer, agent, 0, future()) })
}

func TestAuthorizeAgentPastExpiryPanics(cur realm, t *testing.T) {
	expectFail(t, "past expiry", func() { authorizeAgent(payer, agent, 100, past()) })
}

func TestAgentPaysWithinCap(cur realm, t *testing.T) {
	beforeDeposit := DepositBalance(payer)
	beforePayeeBank := bankBalance(payee)
	id := createFundedInvoice(cur, 300000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 1000000, future())
	testing.SetOriginCaller(agent)
	PayInvoiceAsAgent(cross(cur), id)
	if GetInvoice(id).Status != StatusPaid {
		t.Errorf("status %d, want Paid", GetInvoice(id).Status)
	}
	allow := GetAgentAllowance(payer, agent)
	if allow.Spent != 300000 {
		t.Errorf("spent %d, want 300000", allow.Spent)
	}
	if AgentRemaining(payer, agent) != 700000 {
		t.Errorf("remaining %d, want 700000", AgentRemaining(payer, agent))
	}
	if bankBalance(payee) != beforePayeeBank+300000 {
		t.Errorf("payee bank balance %d, want %d", bankBalance(payee), beforePayeeBank+300000)
	}
	// The agent spent the payer's deposit, not its own.
	if DepositBalance(agent) != 0 {
		t.Errorf("agent deposit %d, want 0", DepositBalance(agent))
	}
	if DepositBalance(payer) != beforeDeposit {
		t.Errorf("payer deposit %d, want %d", DepositBalance(payer), beforeDeposit)
	}
}

func TestAgentCapCumulativeAcrossInvoices(cur realm, t *testing.T) {
	// Cap 500000. Two 200000 invoices pay fine (spent 400000); a third
	// 200000 invoice would take spent to 600000, over the cap.
	fundPayer(cur, 600000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 500000, future())
	id1 := createInvoice(payer, payee, 200000, "first", future())
	id2 := createInvoice(payer, payee, 200000, "second", future())
	id3 := createInvoice(payer, payee, 200000, "third", future())
	testing.SetOriginCaller(agent)
	PayInvoiceAsAgent(cross(cur), id1)
	PayInvoiceAsAgent(cross(cur), id2)
	if AgentRemaining(payer, agent) != 100000 {
		t.Errorf("remaining %d, want 100000", AgentRemaining(payer, agent))
	}
	expectFail(t, "cumulative cap exceeded", func() { PayInvoiceAsAgent(cross(cur), id3) })
}

func TestAgentCannotPayOverCapInOneInvoice(cur realm, t *testing.T) {
	fundPayer(cur, 1000000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 100000, future())
	id := createInvoice(payer, payee, 200000, "too big", future())
	testing.SetOriginCaller(agent)
	expectFail(t, "single invoice over cap", func() { PayInvoiceAsAgent(cross(cur), id) })
}

func TestAgentPaysExactCap(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 250000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 250000, future())
	testing.SetOriginCaller(agent)
	PayInvoiceAsAgent(cross(cur), id)
	if AgentRemaining(payer, agent) != 0 {
		t.Errorf("remaining %d, want 0 after exact-cap payment", AgentRemaining(payer, agent))
	}
}

func TestAgentPaymentAfterExpiryPanics(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 1000000, now()+100)
	// Advance the chain 25 heights (25 * 5s = 125s), past the expiry.
	testing.SkipHeights(25)
	testing.SetOriginCaller(agent)
	expectFail(t, "payment after expiry", func() { PayInvoiceAsAgent(cross(cur), id) })
	if AgentRemaining(payer, agent) != 0 {
		t.Errorf("remaining %d, want 0 after expiry", AgentRemaining(payer, agent))
	}
}

func TestRevokedAgentCannotPay(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 1000000, future())
	RevokeAgent(cross(cur), agent)
	testing.SetOriginCaller(agent)
	expectFail(t, "revoked agent pays", func() { PayInvoiceAsAgent(cross(cur), id) })
}

func TestUnauthorizedAgentCannotPay(cur realm, t *testing.T) {
	id := createFundedInvoice(cur, 100000)
	testing.SetOriginCaller(stranger)
	expectFail(t, "unauthorized agent pays", func() { PayInvoiceAsAgent(cross(cur), id) })
}

func TestRevokeUnauthorizedAgentPanics(cur realm, t *testing.T) {
	expectFail(t, "revoke never-authorized agent", func() { revokeAgent(payer, stranger) })
}

func TestReauthorizeResetsSpent(cur realm, t *testing.T) {
	fundPayer(cur, 1000000)
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 500000, future())
	id1 := createInvoice(payer, payee, 200000, "first", future())
	testing.SetOriginCaller(agent)
	PayInvoiceAsAgent(cross(cur), id1)
	if GetAgentAllowance(payer, agent).Spent != 200000 {
		t.Errorf("spent %d, want 200000", GetAgentAllowance(payer, agent).Spent)
	}
	// Re-authorize with a new cap: spent resets to zero.
	testing.SetOriginCaller(payer)
	AuthorizeAgent(cross(cur), agent, 800000, future())
	allow := GetAgentAllowance(payer, agent)
	if allow.Spent != 0 || allow.Cap != 800000 || !allow.Active {
		t.Errorf("re-authorized allowance wrong: %+v", allow)
	}
	if AgentRemaining(payer, agent) != 800000 {
		t.Errorf("remaining %d, want 800000", AgentRemaining(payer, agent))
	}
}

func TestAgentRemainingZeroWhenInactive(cur realm, t *testing.T) {
	if AgentRemaining(payer, stranger) != 0 {
		t.Errorf("remaining %d, want 0 for never-authorized agent", AgentRemaining(payer, stranger))
	}
	allow := GetAgentAllowance(payer, stranger)
	if allow.Active || allow.Cap != 0 || allow.Spent != 0 {
		t.Errorf("unknown allowance should read as zeros, got %+v", allow)
	}
}

// ------------------------------------------------------------------
// Getters, Render, formatting
// ------------------------------------------------------------------

func TestInvoiceCountIncrements(cur realm, t *testing.T) {
	before := InvoiceCount()
	createInvoice(payer, payee, 100, "one", future())
	createInvoice(payer, payee, 200, "two", future())
	if InvoiceCount() != before+2 {
		t.Errorf("count %d, want %d", InvoiceCount(), before+2)
	}
}

func TestRenderShowsInvoices(cur realm, t *testing.T) {
	createInvoice(payer, payee, 500000, "API credits", future())
	out := Render("")
	if !strings.Contains(out, "Payables") {
		t.Errorf("render missing title")
	}
	if !strings.Contains(out, "API credits") {
		t.Errorf("render missing invoice memo")
	}
	if !strings.Contains(out, "0.500000") {
		t.Errorf("render missing formatted amount 0.500000")
	}
	// A memo carrying table-breaking characters must be escaped, not
	// printed raw into the markdown table.
	createInvoice(payer, payee, 100, "a|b\nc", future())
	out = Render("")
	if strings.Contains(out, "a|b") {
		t.Errorf("render leaked a raw pipe from the memo")
	}
	if !strings.Contains(out, "a/b c") {
		t.Errorf("render did not show the sanitized memo")
	}
}

func TestFormatGNOT(cur realm, t *testing.T) {
	if formatGNOT(0) != "0.000000" {
		t.Errorf("formatGNOT(0) = %q", formatGNOT(0))
	}
	if formatGNOT(1) != "0.000001" {
		t.Errorf("formatGNOT(1) = %q", formatGNOT(1))
	}
	if formatGNOT(1500000) != "1.500000" {
		t.Errorf("formatGNOT(1500000) = %q", formatGNOT(1500000))
	}
	if formatGNOT(100000000) != "100.000000" {
		t.Errorf("formatGNOT(100000000) = %q", formatGNOT(100000000))
	}
}
