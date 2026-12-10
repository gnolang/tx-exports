// Realm loans (v3) is an unsecured term loan with a fixed installment schedule
// and a flat finance charge, holding real ugnot. A loan exists only once its
// borrower has accepted it.
//
// V3 IS THE SUCCESSOR OF gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/loans/v2,
// which stays live and immutable, as does v1. It changes two things and
// nothing else:
//
//   - W3C-3, borrower consent (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md; shown
//     on onyx-1 by a dry run in docs/lifecycle_2026-12/loans_v2.md). v2's Open
//     paid the principal to any address and recorded a loan against it in the
//     same call, so anyone could Default it after grace and leave a permanent
//     "defaulted" record against an address that never agreed. In v3 the
//     lender makes an OFFER: the principal is escrowed in this realm and the
//     terms are fixed, including the protocol fee, which is snapshotted at
//     Offer. The named borrower ACCEPTS with a direct call (the same kind of
//     call Repay needs). Accept pays the principal out in that call, and the
//     schedule starts at the acceptance height. A loan record is created only
//     by Accept, so no loan, and therefore no defaulted loan, can exist for an
//     address that did not accept. An offer that is not accepted ends in
//     CancelOffer. The lender (withdrawing) or the borrower (declining) may
//     call it at any time. From the offer's expiry height on, ANYONE may call
//     it, so an abandoned offer cannot hold a slot forever. Every cancel pays
//     the escrowed principal back to the LENDER, whoever calls it. Open offers
//     are capped per lender (MaxOpenOffersPerLender), and open offers count
//     toward the lender's MaxLoansPerLender, so an offer accepted in time is
//     never refused on quota. There is deliberately NO realm-wide cap on open
//     offers (pre-deploy review S1): each offer pays its own storage deposit
//     and nothing iterates over offers, so a shared cap protected nothing and
//     let one actor with many addresses hold it indefinitely by cancelling and
//     re-offering before expiry. Escrowed principal is part of Liabilities()
//     and so of SweepDenom's reserve.
//   - Views of money owed. ScheduledDue, AmountDueNow and Outstanding kept
//     reporting an amount owed on a defaulted loan (and ScheduledDue on a
//     repaid one), an amount Repay refuses to take. In v3 all three return 0
//     for a loan that is not active. The shortfall recorded at default stays
//     readable through the new Shortfall view, and the loan page shows it.
//
// The CURE WINDOW does not change, and whether to keep it is an open
// decision for the operator: after the grace height a borrower may still
// Repay, and repaying in full ends the loan Repaid, until someone calls
// Default.
//
// The rest of this comment is v2's, unchanged except three passages that
// described Open: the lender/borrower sentences of v1's opening paragraph,
// the custody section and the realm-caller caveat, which now describe Offer
// and Accept.
//
// V2 IS THE SUCCESSOR OF gno.land/r/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/loans,
// which stays live and immutable. It changes three things, found by the
// portfolio audit of 2026-12-04 (docs/PORTFOLIO_SECURITY_AUDIT_2026-12.md),
// and nothing else:
//
//   - W2D-1 and W3C-2: Open accepted any borrower that passed IsValid,
//     including the all-uppercase spelling of a real address. That spelling
//     is a different address value from the lowercase one its owner signs
//     with, so the named borrower could never Repay (the loan could only end
//     Defaulted), and the lender == borrower check was bypassed by the
//     uppercase spelling of the lender's own address. Open also accepted this
//     realm's own address as borrower; the principal was then "disbursed" to
//     the realm itself, stayed outside Liabilities, and the fee recipient
//     could sweep it. v2 takes only a valid, lowercase borrower that is not
//     this realm.
//   - W2D-8: SetFeeRecipient and TransferAdmin accepted the uppercase
//     spelling too (the named party could never act) and this realm's own
//     address. v2 refuses both.
//   - W3C-1: the schedule was k × ceil(total/N), capped at the total. For an
//     in-bounds loan such as 1000 ugnot over 60 installments that reaches the
//     whole total after installment 59 and leaves installment 60 at zero, the
//     opposite of what this comment promised. v2's cumulative schedule is
//     ceil(total × k / N); see the schedule paragraph below, which is the one
//     part of v1's text that is rewritten.
//
// The rest of this comment is v1's, except that paragraph and one link
// written as plain text.
//
// Realm loans is an unsecured term loan with a fixed installment schedule and
// a flat finance charge, holding real ugnot. A LENDER offers a loan to a named
// BORROWER by attaching the principal, which the realm escrows; the borrower
// ACCEPTS, and the realm disburses the principal to the borrower in that
// call (v3); the borrower REPAYS over a fixed number of
// installments; each repayment credits the lender's pull-claimable balance,
// the protocol fee splitting off at the ledger. A loan whose installments go
// unpaid past a grace window is permissionlessly DEFAULT-able — a recorded
// state, not a seizure, because v1 is unsecured.
//
// It is the one financial primitive this portfolio never had: CREDIT. The
// accounting realms RECORD obligations (r/invoices, r/receivables — p/aging's
// own doc lists "invoices, loans, dues") and the disbursement realms pay a
// KNOWN TOTAL out on a schedule (r/vesting, r/payroll, r/budgets). A loan is
// the asymmetric opposite: principal OUT once, a LARGER total back over time,
// plus the finance charge and the default state a disbursement realm has no
// use for. See onyx/r/loans/DISCOVERY.md in the source repository.
//
// # Custody — the conservation invariant is the product
//
// This is the first custodial realm the factory has selected since the
// publishers (r/latefees, r/cashflow), so the monetary invariant governs it
// exactly as it does r/subscriptions and r/meters:
//
//	Held == Σ escrowed offer principal + Σ lender-claimable + fee pot
//	     == Liabilities()   (== Escrowed() + feeledger.Liabilities())
//
// In v3 the principal IS held across transactions, but only while an offer is
// open: [Offer] receives it into escrow, and it leaves by exactly one of two
// paths, [Accept] (to the borrower) or [CancelOffer] (back to the lender).
// Both paths delete the offer and release its escrow in the same call. No
// path strands it: the lender or the borrower may cancel at any time, and
// anyone may from the offer's expiry height on. Once accepted, the principal
// has been disbursed, so the coins held for a live loan are only repayments
// awaiting the lender's [Claim]. A stuck or abandoned LOAN therefore strands no
// principal, and the only value at risk is the lender's expected return, which
// is the real nature of unsecured credit and is disclosed, not engineered
// away.
//
// # The finance charge is FLAT in v1, and that is a scope decision
//
// The total repayable is `principal + floor(principal × rateBps / 10000)` — a
// flat charge over the whole term, NOT compounding and NOT accruing per block.
// The schedule (v2) is cumulative: once k of the N installment due-heights
// have passed, the amount scheduled due is exactly ceil(total × k / N),
// computed as q×k + ceil(r×k / N) with q = total / N and r = total mod N, so
// no intermediate product can overflow (q×k <= total, r×k < N×N). Installment
// k is therefore ceil(total×k/N) − ceil(total×(k−1)/N): every installment is
// floor(total/N) or ceil(total/N), exactly r of them are the larger one, the
// FINAL one is floor(total/N), and the N of them sum to exactly the total
// (the cross-foot). No installment is zero, because every in-bounds loan has
// total >= MinPrincipal = 1000 > MaxInstallments = 60, so floor(total/N) >= 16.
// Compounding interest and a tiered-by-duration rate (which
// p/tiers could price) are a later version (this v2 does not add them): pricing them in v1 would add an accrual
// surface whose bugs are the ones lending audits most often find.
//
// # Default is a state, not a seizure — there is no collateral in v1
//
// A borrower past the grace window who has not repaid in full is Default-able
// by anyone (like the sibling realms' valves). It freezes the loan and records
// the shortfall; no coins move, because there is nothing to seize. Secured
// lending is a later version (not this v2).
//
// REALM-CALLER CAVEAT, inherited from the siblings: coinio's receipt guard
// admits only EOA payers, so the LENDER (who funds Offer) and any REPAYER (who
// funds Repay) are EOAs. The BORROWER is a parameter, and an offer may name
// another realm's address, but [Accept] admits only the named borrower calling
// directly from its own account (IsUserCall), the same kind of caller Repay
// needs. So a realm can never accept, an offer to one can only be cancelled,
// and no loan can be created that its borrower is structurally unable to
// repay (v3). assertNoSend reads the ORIGIN envelope, so every non-payable
// function refuses any transaction that attached coins anywhere.
package loans

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/coinio"
	"gno.land/p/g1qp5pt8cdq2f6kfdamn3yuxwg6quqnfpyewzz39/feeledger"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Denom is the only asset this realm accepts.
const Denom = "ugnot"

// MaxFeeBps is the hard protocol-fee cap: 1000 bps = 10%.
const MaxFeeBps = int64(1000)

// Loan status values. Repaid and Defaulted are terminal.
const (
	LoanActive    = "active"
	LoanRepaid    = "repaid"
	LoanDefaulted = "defaulted"
)

// Input bounds.
const (
	// MinPrincipal keeps a loan from being dust; MaxPrincipal keeps
	// principal × rateBps and the total far from int64 overflow (the
	// checked arithmetic still guards it). The lender must ATTACH the
	// principal, so the real ceiling is their balance.
	MinPrincipal = int64(1_000)
	MaxPrincipal = int64(1_000_000_000_000) // 1,000,000 GNOT

	// MaxRateBps caps the flat finance charge at 100% of principal over the
	// whole term. A 0 rate is a legitimate interest-free loan.
	MaxRateBps = int64(10_000)

	// Installment-count and period bounds. The period bounds match the
	// sibling realms: the floor keeps repayment off a per-block treadmill,
	// the ceiling keeps schedule arithmetic far from overflow.
	MinInstallments = int64(1)
	MaxInstallments = int64(60)
	MinPeriodBlocks = int64(10)
	MaxPeriodBlocks = int64(7_500_000)

	// MaxLoansPerLender bounds one lender's stored loans; terminal loans do
	// NOT free the slot, because a Repaid/Defaulted loan is a permanent
	// record a borrower and auditor may need to read.
	MaxLoansPerLender = 50

	// Offer bounds (v3). An offer is acceptable from its offer height up to,
	// but not including, offer height + acceptBlocks (its expiry height).
	// From the expiry height on, Accept refuses and anyone may CancelOffer.
	// The floor matches MinPeriodBlocks. The ceiling is about eight days at
	// onyx-1's measured ~3.6 s per block. It bounds how long an abandoned
	// offer keeps its escrow and storage locked before anyone may cancel it.
	MinAcceptBlocks = int64(10)
	MaxAcceptBlocks = int64(200_000)

	// MaxOpenOffersPerLender bounds one lender's OPEN offers. Accept and
	// CancelOffer free the slot. Open offers also count toward
	// MaxLoansPerLender (stored loans + open offers <= MaxLoansPerLender), so
	// Accept never fails on quota.
	MaxOpenOffersPerLender = 10

	// RenderLimit bounds every rendered list — an unbounded Render was
	// YELLOW in three prior audits.
	RenderLimit = 20
)

type loan struct {
	id           int64
	lender       address
	borrower     address
	principal    int64
	total        int64 // principal + finance charge, the sum repayable
	installments int64
	periodBlocks int64
	feeBps       int64 // snapshotted at Offer (v3), split off each repayment
	startHeight  int64 // disbursement height; installment k due at start + k·period
	repaid       int64 // cumulative repaid toward total
	status       string
}

// offer is an unaccepted loan (v3). It exists only while open. Accept turns
// it into a loan, and CancelOffer refunds it. Both delete it.
type offer struct {
	id           int64
	lender       address
	borrower     address
	principal    int64 // escrowed in this realm while the offer is open
	total        int64 // principal + finance charge, fixed at Offer
	installments int64
	periodBlocks int64
	feeBps       int64 // snapshotted at Offer, carried into the loan
	offeredAt    int64
	expiresAt    int64 // offeredAt + acceptBlocks: first height Accept refuses
}

var (
	admin        address
	pendingAdmin address
	feeRecipient address
	feeBps       int64 // snapshotted into NEW loans

	self   address
	nextID int64

	loans     = avl.NewTree() // padID(id)        -> *loan
	lenderNum = avl.NewTree() // lender.String()  -> *int64, stored loans
	ledger    = feeledger.MustNew(MaxFeeBps)

	// v3: open offers and their escrow.
	nextOfferID int64
	escrowed    int64           // Σ principal of open offers
	offers      = avl.NewTree() // padID(offerID)  -> *offer, OPEN offers only
	lenderOpen  = avl.NewTree() // lender.String() -> *int64, open offers
)

func init() {
	admin = unsafe.OriginCaller()
	feeRecipient = admin
	self = unsafe.CurrentRealm().Address()
}

// --- lender side ---

// Offer proposes a loan (v3; it replaces v2's Open). The caller (the lender)
// attaches the principal, which this realm ESCROWS. Nothing is paid to the
// borrower and no loan is recorded until the borrower calls [Accept]. The
// terms are fixed here: a flat finance charge of rateBps of the principal,
// repayable over `installments` installments of `periodBlocks` blocks each,
// counted from the acceptance height. The current protocol fee is
// snapshotted in, so an admin fee change after the offer does not change
// what the lender agreed to. The offer can be accepted until height
// offer height + acceptBlocks (exclusive). Returns the offer id. Offer ids
// and loan ids are separate sequences.
func Offer(cur realm, borrower address, rateBps, installments, periodBlocks, acceptBlocks int64) int64 {
	lender, principal := coinio.Receive(0, cur, Denom)
	// A valid, LOWERCASE address only (audit 2026-12, W2D-1): the
	// all-uppercase spelling passes IsValid but is a different address value
	// from the lowercase one every signer presents, so a borrower named that
	// way could never Repay, and it slipped past the lender check below.
	if !borrower.IsValid() || string(borrower) != strings.ToLower(string(borrower)) {
		panic("borrower must be a valid address, written in lowercase")
	}
	// Never this realm itself (W3C-2): the principal would be paid from the
	// realm to the realm, stay held outside Liabilities, and be sweepable.
	if borrower == self {
		panic("this realm cannot be the borrower")
	}
	// lender is the canonical caller address and borrower is now lowercase,
	// so string equality here is account equality.
	if borrower == lender {
		panic("lender and borrower must differ")
	}
	if principal < MinPrincipal || principal > MaxPrincipal {
		panic("principal must be " + itoa(MinPrincipal) + ".." + itoa(MaxPrincipal) + Denom)
	}
	if rateBps < 0 || rateBps > MaxRateBps {
		panic("rateBps must be 0.." + itoa(MaxRateBps))
	}
	if installments < MinInstallments || installments > MaxInstallments {
		panic("installments must be " + itoa(MinInstallments) + ".." + itoa(MaxInstallments))
	}
	if periodBlocks < MinPeriodBlocks || periodBlocks > MaxPeriodBlocks {
		panic("periodBlocks must be " + itoa(MinPeriodBlocks) + ".." + itoa(MaxPeriodBlocks))
	}
	if acceptBlocks < MinAcceptBlocks || acceptBlocks > MaxAcceptBlocks {
		panic("acceptBlocks must be " + itoa(MinAcceptBlocks) + ".." + itoa(MaxAcceptBlocks))
	}
	charge, ok := mulDivChecked(principal, rateBps, 10_000)
	if !ok {
		panic("finance charge overflow")
	}
	total, ok := addChecked(principal, charge)
	if !ok {
		panic("total overflow")
	}

	// Quotas. Open offers count toward MaxLoansPerLender, so an offer accepted
	// in time always fits the lender's loan quota and Accept cannot fail on it.
	n := counter(lenderNum, lender)
	open := counter(lenderOpen, lender)
	if *n+*open >= MaxLoansPerLender {
		panic("per-lender loan limit reached (stored loans plus open offers)")
	}
	if *open >= MaxOpenOffersPerLender {
		panic("per-lender open-offer limit reached")
	}

	now := runtime.ChainHeight()
	expiresAt, ok := addChecked(now, acceptBlocks)
	if !ok {
		panic("expiry height overflow")
	}

	id := nextOfferID
	nextOfferID++
	offers.Set(padID(id), &offer{
		id:           id,
		lender:       lender,
		borrower:     borrower,
		principal:    principal,
		total:        total,
		installments: installments,
		periodBlocks: periodBlocks,
		feeBps:       feeBps,
		offeredAt:    now,
		expiresAt:    expiresAt,
	})
	*open++
	escrowed += principal

	chain.Emit("OfferMade",
		"offerId", itoa(id),
		"lender", lender.String(),
		"borrower", borrower.String(),
		"principal", itoa(principal),
		"total", itoa(total),
		"installments", itoa(installments),
		"periodBlocks", itoa(periodBlocks),
		"feeBps", itoa(feeBps),
		"expiresAt", itoa(expiresAt),
	)
	return id
}

// Accept turns an open offer into a loan (v3). Only the offer's named
// borrower may accept, calling directly from its own account (IsUserCall,
// the kind of call Repay needs, so no loan is created that its borrower
// cannot repay), and only before the offer's expiry height. The escrowed
// principal is paid to the borrower in this call, the loan is recorded with
// the offer's terms, and its schedule starts at this height. Returns the loan
// id.
func Accept(cur realm, offerID int64) int64 {
	assertNoSend()
	o := mustOffer(offerID)
	caller := cur.Previous()
	if caller.Address() != o.borrower {
		panic("only the named borrower may accept this offer")
	}
	if !caller.IsUserCall() {
		panic("accept with a direct call from the borrower's own account")
	}
	now := runtime.ChainHeight()
	if now >= o.expiresAt {
		panic("offer expired at height " + itoa(o.expiresAt))
	}

	// Effects first: close the offer and release its escrow, then record the
	// loan. The lender's quota was reserved at Offer (stored loans plus open
	// offers), so this increment cannot exceed MaxLoansPerLender.
	closeOffer(o)
	n := counter(lenderNum, o.lender)
	id := nextID
	nextID++
	loans.Set(padID(id), &loan{
		id:           id,
		lender:       o.lender,
		borrower:     o.borrower,
		principal:    o.principal,
		total:        o.total,
		installments: o.installments,
		periodBlocks: o.periodBlocks,
		feeBps:       o.feeBps,
		startHeight:  now,
		status:       LoanActive,
	})
	*n++

	// Then disburse. coinio.Payout panics on failure, reverting all of the
	// above with it.
	coinio.Payout(0, cur, o.borrower, Denom, o.principal)

	chain.Emit("LoanOpened",
		"loanId", itoa(id),
		"offerId", itoa(offerID),
		"lender", o.lender.String(),
		"borrower", o.borrower.String(),
		"principal", itoa(o.principal),
		"total", itoa(o.total),
		"installments", itoa(o.installments),
		"feeBps", itoa(o.feeBps),
	)
	return id
}

// CancelOffer ends an open offer and pays its escrowed principal back to the
// LENDER, whoever calls it (v3). The lender (withdrawing the offer) and the
// borrower (declining it) may cancel at any time. ANYONE may cancel from the
// offer's expiry height on, so an abandoned offer cannot hold the lender's
// principal, a lender slot or a realm-wide slot past its expiry. A third
// party gains nothing from the refund. The storage deposit freed by deleting
// the offer goes to whoever's transaction frees it, as everywhere on the
// chain.
func CancelOffer(cur realm, offerID int64) {
	assertNoSend()
	o := mustOffer(offerID)
	caller := cur.Previous().Address()
	now := runtime.ChainHeight()
	party := caller == o.lender || caller == o.borrower
	if !party && now < o.expiresAt {
		panic("only the lender or the borrower may cancel before height " + itoa(o.expiresAt))
	}
	route := "withdrawn"
	if now >= o.expiresAt {
		route = "expired"
	} else if caller == o.borrower {
		route = "declined"
	}

	// Effects first, then the refund.
	closeOffer(o)
	coinio.Payout(0, cur, o.lender, Denom, o.principal)

	chain.Emit("OfferCancelled",
		"offerId", itoa(offerID),
		"lender", o.lender.String(),
		"borrower", o.borrower.String(),
		"refund", itoa(o.principal),
		"by", caller.String(),
		"route", route,
	)
}

// Claim sends amount ugnot of the caller's claimable balance (repayments
// collected on their loans, net of the protocol fee) back to the caller.
func Claim(cur realm, amount int64) {
	assertNoSend()
	caller := cur.Previous().Address()
	if err := ledger.Withdraw(caller.String(), amount); err != nil {
		panic(err)
	}
	coinio.Payout(0, cur, caller, Denom, amount)
	chain.Emit("Claim", "to", caller.String(), "amount", itoa(amount))
}

// ClaimAll sends the caller's entire claimable balance back to the caller.
func ClaimAll(cur realm) {
	assertNoSend()
	caller := cur.Previous().Address()
	amount, err := ledger.WithdrawAll(caller.String())
	if err != nil {
		panic(err)
	}
	if amount == 0 {
		panic("nothing to claim")
	}
	coinio.Payout(0, cur, caller, Denom, amount)
	chain.Emit("Claim", "to", caller.String(), "amount", itoa(amount))
}

// --- borrower side ---

// Repay pays toward the caller's own loan. The caller must be the loan's
// borrower; the attached amount must be positive and must not exceed the
// outstanding balance. The payment credits the lender's claimable balance (the
// protocol fee splitting off at the ledger); when the cumulative repaid equals
// the total, the loan is Repaid. Repaying ahead of schedule is allowed.
func Repay(cur realm, loanID int64) {
	payer, amount := coinio.Receive(0, cur, Denom)
	l := mustLoan(loanID)
	if payer != l.borrower {
		panic("only the borrower may repay this loan")
	}
	if l.status != LoanActive {
		panic("loan is " + l.status)
	}
	if amount <= 0 {
		panic("attach a positive repayment")
	}
	outstanding := l.total - l.repaid
	if amount > outstanding {
		panic("repayment " + itoa(amount) + " exceeds the outstanding balance " + itoa(outstanding))
	}

	credited, fee := ledger.MustDeposit(l.lender.String(), amount, l.feeBps)
	l.repaid += amount
	if l.repaid == l.total {
		l.status = LoanRepaid
	}

	chain.Emit("Repaid",
		"loanId", itoa(loanID),
		"borrower", l.borrower.String(),
		"amount", itoa(amount),
		"repaidTotal", itoa(l.repaid),
		"credited", itoa(credited),
		"fee", itoa(fee),
		"status", l.status,
	)
}

// Default marks an active loan defaulted once it is past its grace window —
// the final installment's due height plus one more period — and not repaid in
// full. Permissionless by design: no loan's terminal state may depend on
// either party acting. No coins move; the shortfall is recorded.
func Default(cur realm, loanID int64) {
	assertNoSend()
	l := mustLoan(loanID)
	if l.status != LoanActive {
		panic("loan is " + l.status)
	}
	if runtime.ChainHeight() < defaultableAt(l) {
		panic("not defaultable until height " + itoa(defaultableAt(l)))
	}
	l.status = LoanDefaulted
	chain.Emit("Defaulted",
		"loanId", itoa(loanID),
		"lender", l.lender.String(),
		"borrower", l.borrower.String(),
		"shortfall", itoa(l.total-l.repaid),
	)
}

// --- administration (two-step transfer, the house pattern) ---

func SetFeeBps(cur realm, bps int64) {
	assertNoSend()
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	if bps < 0 || bps > MaxFeeBps {
		panic("fee must be 0.." + itoa(MaxFeeBps) + " bps")
	}
	feeBps = bps
	chain.Emit("FeeSet", "bps", itoa(bps))
}

func SetFeeRecipient(cur realm, recipient address) {
	assertNoSend()
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	// Valid, lowercase, and not this realm (audit 2026-12, W2D-8): an
	// uppercase spelling or the realm's own address can never call
	// WithdrawFees, so the fee pot would wait for the admin to re-point it.
	if !recipient.IsValid() || string(recipient) != strings.ToLower(string(recipient)) {
		panic("recipient must be a valid address, written in lowercase")
	}
	if recipient == self {
		panic("this realm cannot be the fee recipient")
	}
	feeRecipient = recipient
	chain.Emit("FeeRecipientSet", "to", recipient.String())
}

func WithdrawFees(cur realm) {
	assertNoSend()
	if cur.Previous().Address() != feeRecipient {
		panic("fee recipient only")
	}
	amount := ledger.WithdrawFees()
	if amount == 0 {
		panic("no fees accrued")
	}
	coinio.Payout(0, cur, feeRecipient, Denom, amount)
	chain.Emit("FeesWithdrawn", "to", feeRecipient.String(), "amount", itoa(amount))
}

// SweepDenom recovers out-of-band coins to the fee recipient. For the ledger
// denom the reserve is Liabilities(): escrowed offer principal (v3), lender
// balances and the fee pot are structurally unreachable.
func SweepDenom(cur realm, denom string) {
	assertNoSend()
	if cur.Previous().Address() != feeRecipient {
		panic("fee recipient only")
	}
	reserve := int64(0)
	if denom == Denom {
		reserve = escrowed + ledger.Liabilities()
	}
	swept := coinio.Sweep(0, cur, feeRecipient, denom, reserve)
	chain.Emit("SurplusSwept", "to", feeRecipient.String(), "coins", itoa(swept)+denom)
}

func TransferAdmin(cur realm, successor address) {
	assertNoSend()
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
	// Valid, lowercase, and not this realm (audit 2026-12, W2D-8): either
	// would stage a successor that can never call AcceptAdmin.
	if !successor.IsValid() || string(successor) != strings.ToLower(string(successor)) {
		panic("successor must be a valid address, written in lowercase")
	}
	if successor == self {
		panic("this realm cannot be the admin")
	}
	pendingAdmin = successor
	chain.Emit("AdminTransferStaged", "to", successor.String())
}

func AcceptAdmin(cur realm) {
	assertNoSend()
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("no admin transfer staged for caller")
	}
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("AdminTransferred", "to", caller.String())
}

// --- views (non-crossing: cross-realm readable) ---

// LoanInfo returns a loan's terms and state.
func LoanInfo(loanID int64) (lender, borrower address, principal, total, repaid, installments, periodBlocks, startHeight int64, status string) {
	l := mustLoan(loanID)
	return l.lender, l.borrower, l.principal, l.total, l.repaid, l.installments, l.periodBlocks, l.startHeight, l.status
}

// InstallmentAmount is the LARGEST installment, ceil(total/installments).
// Installment k is ceil(total×k/N) − ceil(total×(k−1)/N), so each one is this
// amount or one ugnot less, exactly (total mod N) of them are this amount, the
// final one is floor(total/N), and the N installments sum to exactly the
// total. (v1's doc said the remainder was carried on the final installment;
// for small totals that final installment was zero or negative — W3C-1.)
func InstallmentAmount(loanID int64) int64 {
	l := mustLoan(loanID)
	return ceilDiv(l.total, l.installments)
}

// Outstanding is what Repay will still take: total − repaid while the loan is
// active, and 0 once it is repaid or defaulted (v3; v2 kept reporting
// total − repaid on a defaulted loan, which Repay refuses). The shortfall of a
// defaulted loan is [Shortfall].
func Outstanding(loanID int64) int64 {
	return outstanding(mustLoan(loanID))
}

// Shortfall is the unpaid part of a DEFAULTED loan, total − repaid, as
// recorded by Default; 0 for an active or repaid loan (v3). It is a record,
// not a payable balance: Repay refuses a defaulted loan.
func Shortfall(loanID int64) int64 {
	l := mustLoan(loanID)
	if l.status != LoanDefaulted {
		return 0
	}
	return l.total - l.repaid
}

// ScheduledDue is the cumulative amount that should have been repaid by the
// current height: ceil(total×k/N) once k installment due-heights have passed,
// which is exactly the total at k = N. Installment k (1-based) is due at
// start + k·period. It is 0 once the loan is repaid or defaulted (v3): no
// payment is scheduled on a loan Repay refuses.
func ScheduledDue(loanID int64) int64 {
	l := mustLoan(loanID)
	if l.status != LoanActive {
		return 0
	}
	return scheduledDue(l, runtime.ChainHeight())
}

// AmountDueNow is how far behind schedule the borrower is right now:
// ScheduledDue − repaid, floored at zero (a borrower who has prepaid is not
// behind). It is 0 once the loan is repaid or defaulted (v3).
func AmountDueNow(loanID int64) int64 {
	l := mustLoan(loanID)
	if l.status != LoanActive {
		return 0
	}
	due := scheduledDue(l, runtime.ChainHeight()) - l.repaid
	if due < 0 {
		return 0
	}
	return due
}

// DefaultableAt is the height at or after which an unpaid loan may be
// Defaulted: the final installment's due height plus one grace period.
func DefaultableAt(loanID int64) int64 { return defaultableAt(mustLoan(loanID)) }

// IsDefaultable reports whether the loan may be Defaulted right now.
func IsDefaultable(loanID int64) bool {
	l := mustLoan(loanID)
	return l.status == LoanActive && runtime.ChainHeight() >= defaultableAt(l) && l.repaid < l.total
}

func HasLoan(loanID int64) bool { return loans.Get(padID(loanID)) != nil }

func LoansOf(lender address) int64 {
	v := lenderNum.Get(lender.String())
	if v == nil {
		return 0
	}
	return *v.(*int64)
}

// --- offer views (v3) ---

// OfferInfo returns an OPEN offer's terms. The schedule starts at the
// acceptance height, so it has no start height yet. expiresAt is the first
// height at which Accept refuses and anyone may cancel. Panics for an offer
// that was never made, or was accepted or cancelled (an offer is deleted
// when it closes; its events remain).
func OfferInfo(offerID int64) (lender, borrower address, principal, total, installments, periodBlocks, offeredAt, expiresAt int64) {
	o := mustOffer(offerID)
	return o.lender, o.borrower, o.principal, o.total, o.installments, o.periodBlocks, o.offeredAt, o.expiresAt
}

// HasOffer reports whether offerID is open (made and neither accepted nor
// cancelled).
func HasOffer(offerID int64) bool { return offers.Get(padID(offerID)) != nil }

// IsAcceptable reports whether the offer is open and before its expiry
// height, so its borrower could Accept it right now.
func IsAcceptable(offerID int64) bool {
	v := offers.Get(padID(offerID))
	if v == nil {
		return false
	}
	return runtime.ChainHeight() < v.(*offer).expiresAt
}

// OpenOffersOf is the number of the lender's open offers.
func OpenOffersOf(lender address) int64 {
	v := lenderOpen.Get(lender.String())
	if v == nil {
		return 0
	}
	return *v.(*int64)
}

func NumOpenOffers() int64 { return int64(offers.Size()) }
func NumOffers() int64     { return nextOfferID }

// Escrowed is the principal held for open offers.
func Escrowed() int64 { return escrowed }

func Admin() address              { return admin }
func PendingAdmin() address       { return pendingAdmin }
func FeeRecipient() address       { return feeRecipient }
func FeeBps() int64               { return feeBps }
func NumLoans() int64             { return nextID }
func ClaimableOf(a address) int64 { return ledger.BalanceOf(a.String()) }
func FeesAccrued() int64          { return ledger.FeesAccrued() }

// Liabilities is everything this realm owes: escrowed offer principal (v3)
// plus lender claimable balances plus the fee pot. Held() == Liabilities()
// whenever no out-of-band coins have arrived.
func Liabilities() int64 { return escrowed + ledger.Liabilities() }

func Held() int64      { return coinio.HeldAt(self, Denom) }
func Address() address { return self }
func Height() int64    { return runtime.ChainHeight() }

// --- internals ---

// outstanding is what Repay will still take: total − repaid while active,
// 0 otherwise (v3).
func outstanding(l *loan) int64 {
	if l.status != LoanActive {
		return 0
	}
	return l.total - l.repaid
}

// closeOffer deletes an open offer and releases its escrow and its lender
// slot (v3). Callers pay the principal out after it.
func closeOffer(o *offer) {
	offers.Remove(padID(o.id))
	open := counter(lenderOpen, o.lender)
	*open--
	escrowed -= o.principal
}

func mustOffer(id int64) *offer {
	v := offers.Get(padID(id))
	if v == nil {
		panic("no open offer " + itoa(id))
	}
	return v.(*offer)
}

// scheduledDue is the cumulative amount owed by `now`: ceil(total×k/N) where
// k is how many installment due-heights have passed (audit 2026-12, W3C-1).
func scheduledDue(l *loan, now int64) int64 {
	if now < l.startHeight {
		return 0
	}
	elapsed := (now - l.startHeight) / l.periodBlocks // installments whose due height passed
	if elapsed >= l.installments {
		return l.total
	}
	if elapsed <= 0 {
		return 0
	}
	return cumulativeDue(l.total, l.installments, elapsed)
}

// cumulativeDue is ceil(total×k/n) for total >= 0, n >= 1 and 0 <= k <= n,
// computed as q×k + ceil(r×k/n) with q = total/n and r = total mod n. Neither
// product can overflow: q×k <= total, and r×k < n×n. v1 used
// min(k × ceil(total/n), total), which reaches the total early and leaves a
// zero final installment whenever (n−1) × ceil(total/n) >= total.
func cumulativeDue(total, n, k int64) int64 {
	q := total / n
	r := total % n
	return q*k + ceilDiv(r*k, n)
}

// defaultableAt is the final installment's due height plus one grace period.
func defaultableAt(l *loan) int64 {
	return l.startHeight + (l.installments+1)*l.periodBlocks
}

func mustLoan(id int64) *loan {
	v := loans.Get(padID(id))
	if v == nil {
		panic("unknown loan " + itoa(id))
	}
	return v.(*loan)
}

func assertNoSend() {
	if !unsafe.OriginSend().IsZero() {
		panic("this function does not accept coins")
	}
}

func counter(tree *avl.Tree, a address) *int64 {
	k := a.String()
	if v := tree.Get(k); v != nil {
		return v.(*int64)
	}
	n := int64(0)
	tree.Set(k, &n)
	return &n
}

// ceilDiv returns ceil(a/b) for positive b; a,b assumed non-negative and b>0
// (installments >= MinInstallments >= 1).
func ceilDiv(a, b int64) int64 {
	if a <= 0 {
		return 0
	}
	return (a + b - 1) / b
}

func addChecked(a, b int64) (int64, bool) {
	s := a + b
	if (b > 0 && s < a) || (b < 0 && s > a) {
		return 0, false
	}
	return s, true
}

func mulChecked(a, b int64) (int64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	p := a * b
	if p/b != a {
		return 0, false
	}
	return p, true
}

// mulDivChecked returns floor(a*b/d) without overflowing on the intermediate
// product, by dividing before multiplying where it can and checking the
// product otherwise. Here d is 10000 and a,b are bounded, so the simple
// checked product suffices; the helper names the intent and guards it.
func mulDivChecked(a, b, d int64) (int64, bool) {
	p, ok := mulChecked(a, b)
	if !ok {
		return 0, false
	}
	return p / d, true
}

func padID(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// --- Render ---

func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case hasPrefix(path, "loan/"):
		return renderLoan(path[len("loan/"):])
	case hasPrefix(path, "offer/"):
		return renderOffer(path[len("offer/"):])
	default:
		return "unknown path; try \"\", \"loan/<id>\" or \"offer/<id>\"\n"
	}
}

func renderHome() string {
	out := "# loans — unsecured term loans with a flat finance charge\n\n"
	out += "Loans: " + itoa(nextID) + " · open offers: " + itoa(int64(offers.Size())) + " (escrowed " +
		itoa(escrowed) + Denom + ") · claimable+fees held: " + itoa(ledger.Liabilities()) + Denom +
		" · fees accrued: " + itoa(ledger.FeesAccrued()) + Denom + "\n\n"
	out += "A loan exists only once its borrower accepts an offer. The realm holds the principal of open offers " +
		"(paid to the borrower on Accept, or back to the lender on cancel) and repayments awaiting Claim.\n\n"
	out += renderOpenOffers()
	out += "## Loans\n\n"
	out += "| id | lender | borrower | principal | total | repaid | status |\n|---|---|---|---|---|---|---|\n"
	shown := int64(0)
	for id := nextID - 1; id >= 0 && shown < RenderLimit; id-- {
		v := loans.Get(padID(id))
		if v == nil {
			continue
		}
		l := v.(*loan)
		out += "| " + itoa(l.id) + " | " + sanitize.TableCell(l.lender.String()) + " | " +
			sanitize.TableCell(l.borrower.String()) + " | " + itoa(l.principal) + Denom + " | " +
			itoa(l.total) + Denom + " | " + itoa(l.repaid) + Denom + " | " + l.status + " |\n"
		shown++
	}
	if nextID > shown {
		out += "\n(" + itoa(shown) + " most recent of " + itoa(nextID) + ")\n"
	}
	return out
}

func renderLoan(idStr string) string {
	id, err := strconv.ParseInt(idStr, 10, 64)
	if err != nil {
		return "bad loan id\n"
	}
	v := loans.Get(padID(id))
	if v == nil {
		return "unknown loan " + idStr + "\n"
	}
	l := v.(*loan)
	now := runtime.ChainHeight()
	out := "# loan " + itoa(l.id) + "\n\n"
	out += "- lender: " + l.lender.String() + "\n"
	out += "- borrower: " + l.borrower.String() + "\n"
	out += "- principal " + itoa(l.principal) + Denom + ", total repayable " + itoa(l.total) + Denom +
		" (finance charge " + itoa(l.total-l.principal) + Denom + ")\n"
	out += "- " + installmentsLine(l) + " every " + itoa(l.periodBlocks) + " blocks, from height " +
		itoa(l.startHeight) + "\n"
	out += "- repaid " + itoa(l.repaid) + Denom + " · outstanding " + itoa(outstanding(l)) + Denom +
		" · status " + l.status
	if l.status == LoanDefaulted {
		out += " · shortfall recorded at default " + itoa(l.total-l.repaid) + Denom + " (Repay is closed)"
	}
	out += "\n"
	if l.status == LoanActive {
		behind := scheduledDue(l, now) - l.repaid
		if behind < 0 {
			behind = 0
		}
		out += "- scheduled-due by now " + itoa(scheduledDue(l, now)) + Denom + " · behind " + itoa(behind) +
			Denom + " · defaultable at height " + itoa(defaultableAt(l)) + "\n"
	}
	return out
}

// installmentsLine states the schedule exactly (audit 2026-12, W3C-1; v1
// printed "N installments of ~ceil(total/N)", which overstated the final
// installment and, for small totals, every installment's sum).
func installmentsLine(l *loan) string { return scheduleLine(l.total, l.installments) }

// scheduleLine is installmentsLine's v2 body, taking the two terms directly
// so an offer page can state the same schedule (v3).
func scheduleLine(total, installments int64) string {
	hi := ceilDiv(total, installments)
	lo := total / installments
	if hi == lo {
		return itoa(installments) + " installments of " + itoa(hi) + Denom
	}
	return itoa(installments) + " installments of " + itoa(lo) + " or " + itoa(hi) + Denom +
		" (" + itoa(total%installments) + " of " + itoa(hi) + Denom + ", the final one " + itoa(lo) + Denom +
		"), summing to exactly " + itoa(total) + Denom
}

// renderOpenOffers lists the most recent open offers, bounded by RenderLimit.
// It walks the tree of OPEN offers only, so closed offers cost nothing here
// (v3).
func renderOpenOffers() string {
	out := "## Open offers\n\n"
	if offers.Size() == 0 {
		return out + "(none)\n\n"
	}
	out += "| offer | lender | borrower | principal | total | installments | acceptable before height |\n" +
		"|---|---|---|---|---|---|---|\n"
	shown := int64(0)
	offers.ReverseIterate("", "", func(_ string, v any) bool {
		o := v.(*offer)
		out += "| " + itoa(o.id) + " | " + sanitize.TableCell(o.lender.String()) + " | " +
			sanitize.TableCell(o.borrower.String()) + " | " + itoa(o.principal) + Denom + " | " +
			itoa(o.total) + Denom + " | " + itoa(o.installments) + " | " + itoa(o.expiresAt) + " |\n"
		shown++
		return shown >= RenderLimit
	})
	if int64(offers.Size()) > shown {
		out += "\n(" + itoa(shown) + " most recent of " + itoa(int64(offers.Size())) + " open)\n"
	}
	return out + "\n"
}

func renderOffer(idStr string) string {
	id, err := strconv.ParseInt(idStr, 10, 64)
	if err != nil {
		return "bad offer id\n"
	}
	v := offers.Get(padID(id))
	if v == nil {
		if id >= 0 && id < nextOfferID {
			return "offer " + itoa(id) + " is closed (accepted or cancelled; see its events)\n"
		}
		return "unknown offer " + idStr + "\n"
	}
	o := v.(*offer)
	now := runtime.ChainHeight()
	out := "# offer " + itoa(o.id) + "\n\n"
	out += "- lender: " + o.lender.String() + "\n"
	out += "- borrower: " + o.borrower.String() + " (no loan exists until this address accepts)\n"
	out += "- principal " + itoa(o.principal) + Denom + " (escrowed), total repayable " + itoa(o.total) + Denom +
		" (finance charge " + itoa(o.total-o.principal) + Denom + ")\n"
	out += "- " + scheduleLine(o.total, o.installments) + " every " + itoa(o.periodBlocks) +
		" blocks, from the acceptance height\n"
	if now < o.expiresAt {
		out += "- acceptable before height " + itoa(o.expiresAt) + "; the lender or the borrower may cancel it now\n"
	} else {
		out += "- expired at height " + itoa(o.expiresAt) + "; anyone may cancel it, refunding the lender\n"
	}
	return out
}

func hasPrefix(s, p string) bool { return len(s) >= len(p) && s[:len(p)] == p }
