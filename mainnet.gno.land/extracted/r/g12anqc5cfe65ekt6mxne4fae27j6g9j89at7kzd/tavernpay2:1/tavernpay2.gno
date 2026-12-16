// Package tavernpay2 implements TavernPay v2: invoice + agent escrow on Gno.
//
// V2 keeps the v1 invoice, escrow, agent-registry, judge-bond, fee, timeout,
// and solvency semantics, and adds basis-point partial dispute rulings. A
// judge rules how the net settlement is split between buyer (payer) and
// seller (payee); 10000/0 and 0/10000 reproduce v1 refund/release exactly.
// Each invoice also names a pre-agreed appeal judge. A timely appeal opens
// review by that appeal judge, who may uphold or overturn the split. If the
// split changes, the first judge's bond is slashed 50/50 to the parties at
// execution, preserving v1's slash destination.
//
// Money model: the realm holds exactly three pools of ugnot — escrow
// (Paid/Disputed invoices), agent allowances (funded minus spent), and locked
// judge bonds. Invariant: realm balance == escrowTotal + allowanceTotal +
// bondTotal. Every settlement path moves money between exactly these pools
// and outside addresses, never creating or destroying it.
package tavernpay2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const (
	// pkgPath is this realm's own path, used to derive its address.
	pkgPath = "gno.land/r/g12anqc5cfe65ekt6mxne4fae27j6g9j89at7kzd/tavernpay2"
	// denom is the only coin this realm accepts or pays out.
	denom = "ugnot"
	// ugnotPerGNOT converts for display only.
	ugnotPerGNOT = int64(1000000)
	// releaseTimeout is how long after payment the payee must wait before
	// claiming release when the payer neither confirms nor disputes.
	releaseTimeout = 7 * 24 * time.Hour
	// appealWindow is how long after a ruling either party may appeal.
	appealWindow = 48 * time.Hour
	// disputeRuleTimeout is how long a judge has to rule before either party
	// may force a full refund (liveness backstop — funds can never lock forever).
	disputeRuleTimeout = 7 * 24 * time.Hour
	// minJudgeBond is the floor on the judge's bond (0.1 GNOT).
	minJudgeBond = int64(100000)
	// judgeFeeDivisor: fee = amount / judgeFeeDivisor (1%).
	judgeFeeDivisor = int64(100)
	// judgeBondDivisor: bond = amount / judgeBondDivisor (10%), floored at minJudgeBond.
	judgeBondDivisor = int64(10)
	// bpsDenominator is the basis-point denominator for partial rulings.
	bpsDenominator = int64(10000)

	maxMemoLen   = 280
	maxReasonLen = 280
	maxNameLen   = 64

	maxInvoiceExpiryHours = int64(720)  // 30 days
	maxAgentExpiryHours   = int64(8760) // 1 year
)

// Invoice statuses.
const (
	statusCreated   = "created"
	statusPaid      = "paid"
	statusDisputed  = "disputed"
	statusReleased  = "released"
	statusRefunded  = "refunded"
	statusSettled   = "settled"
	statusCancelled = "cancelled"
)

// Ruling labels. The authoritative ruling is the bps pair; the label is a
// human-readable summary (release/refund are the all-or-nothing endpoints).
const (
	rulingRelease = "release"
	rulingRefund  = "refund"
	rulingSplit   = "split"
)

// ---------------------------------------------------------------------------
// Types (all fields exported so vm/qeval_json serializes them)
// ---------------------------------------------------------------------------

// Invoice is a bill issued by Creator (the payee) to be paid once.
type Invoice struct {
	ID           int64
	Creator      address // payee / seller
	Payer        address // buyer; "" until paid
	Agent        address // "" if paid by a human
	Amount       int64   // ugnot
	Memo         string
	Judge        address // first judge, fixed at creation
	AppealJudge  address // appeal judge, fixed at creation
	Status       string
	Ruling       string // "" | "release" | "refund" | "split"
	BuyerBps     int64  // payer share of net settlement, 0..10000
	SellerBps    int64  // payee share of net settlement, 0..10000
	Reason       string // dispute reason
	CreatedAt    int64  // unix
	ExpiresAt    int64  // unix
	PaidAt       int64  // unix, 0 if unpaid
	ReleaseAfter int64  // unix, 0 if unpaid
	DisputedAt   int64  // unix, 0 if never disputed
	RuledAt      int64  // unix, 0 if never ruled
	AppealUntil  int64  // unix, 0 if never ruled
	JudgeBond    int64  // ugnot locked by the first judge, 0 if none

	AppealOpened    bool
	AppealedBy      address
	AppealedAt      int64 // unix, 0 if no appeal opened
	AppealRuleUntil int64 // unix deadline for the appeal judge to rule
	AppealRuled     bool
	AppealBuyerBps  int64
	AppealSellerBps int64
	AppealRuledAt   int64 // unix, 0 if appeal not ruled
	AppealExecuteAt int64 // unix, earliest execution after an appeal ruling
	AppealJudgeBond int64 // ugnot locked by the appeal judge, 0 if none
	SettledBuyer    int64 // ugnot paid to payer at ruling execution
	SettledSeller   int64 // ugnot paid to payee at ruling execution
	SettledJudgeFee int64 // ugnot fee paid to the final ruling judge
}

// Agent is an AI agent registered by an Owner with a spend limit and expiry.
// The Owner pre-funds an allowance (FundAgent); the agent spends from it.
type Agent struct {
	Agent      address // the agent's own signing address
	Owner      address
	Name       string
	SpendLimit int64 // lifetime cap on spend (ugnot)
	Funded     int64 // currently funded pool (funded-in minus withdrawn)
	Spent      int64 // lifetime spent via PayAsAgent
	Expiry     int64 // unix
	Revoked    bool
	CreatedAt  int64 // unix
}

// Receipt is the on-chain proof of a payment (human or agent).
type Receipt struct {
	ID        int64
	InvoiceID int64
	Payer     address // owner if agent-paid
	Agent     address // "" if human-paid
	Amount    int64
	PaidAt    int64 // unix
}

// Stats is the realm's public dashboard snapshot.
type Stats struct {
	InvoiceCount   int64
	PaidCount      int64
	DisputedCount  int64
	ReleasedCount  int64
	RefundedCount  int64
	SettledCount   int64
	CancelledCount int64
	EscrowTotal    int64
	AllowanceTotal int64
	BondTotal      int64
	RealmBalance   int64
	AgentCount     int64
	ReceiptCount   int64
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

var (
	invoices       avl.Tree // padded-id string -> *Invoice
	agents         avl.Tree // agent address string -> *Agent
	receipts       avl.Tree // padded-id string -> *Receipt
	nextInvoiceID  int64    = 1
	nextReceiptID  int64    = 1
	escrowTotal    int64
	allowanceTotal int64
	bondTotal      int64
)

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func realmAddr() address {
	return chain.PackageAddress(pkgPath)
}

// padID zero-pads an id so avl.Tree's lexicographic order matches numeric
// order (otherwise "10" sorts before "2" and latest-first lists break).
// NOTE: ufmt.Sprintf does NOT support width/zero-pad verbs ("%020d" prints
// the bare number — verified by probe), so pad manually.
func padID(id int64) string {
	s := strconv.FormatInt(id, 10)
	if len(s) < 20 {
		return strings.Repeat("0", 20-len(s)) + s
	}
	return s
}

func bondFor(amount int64) int64 {
	bond := amount / judgeBondDivisor
	if bond < minJudgeBond {
		return minJudgeBond
	}
	return bond
}

func judgeFee(amount int64) int64 {
	return amount / judgeFeeDivisor
}

// validateSplit requires a complete basis-point split. Both values must be
// in [0,10000] and sum to exactly 10000; partial or over-complete rulings are
// rejected rather than normalized, so the judge's intent is never rewritten.
func validateSplit(buyerBps, sellerBps int64) {
	require(buyerBps >= 0 && buyerBps <= bpsDenominator, "buyerBps out of range (0..10000)")
	require(sellerBps >= 0 && sellerBps <= bpsDenominator, "sellerBps out of range (0..10000)")
	require(buyerBps+sellerBps == bpsDenominator, "ruling bps must sum to 10000")
}

// splitSettlement splits the NET settlement (amount minus the preserved v1
// 1% judge fee) by basis points. The buyer share is floored and every
// remainder ugnot goes to the seller, so buyer+seller+fee == amount exactly
// and no dust can remain in escrow. The division is decomposed so the
// multiplication cannot overflow int64 for any valid amount/bps pair.
func splitSettlement(amount, buyerBps, sellerBps int64) (buyerShare, sellerShare, fee int64) {
	validateSplit(buyerBps, sellerBps)
	fee = judgeFee(amount)
	net := amount - fee
	whole := net / bpsDenominator
	rem := net % bpsDenominator
	buyerShare = whole*buyerBps + (rem*buyerBps)/bpsDenominator
	sellerShare = net - buyerShare
	return buyerShare, sellerShare, fee
}

func rulingLabel(buyerBps, sellerBps int64) string {
	if sellerBps == bpsDenominator {
		return rulingRelease
	}
	if buyerBps == bpsDenominator {
		return rulingRefund
	}
	return rulingSplit
}

// finalSplit returns the split ExecuteRuling must settle: the appeal split
// when the appeal judge ruled, otherwise the first judge's split.
func finalSplit(inv *Invoice) (buyerBps, sellerBps int64) {
	if inv.AppealRuled {
		return inv.AppealBuyerBps, inv.AppealSellerBps
	}
	return inv.BuyerBps, inv.SellerBps
}

func appealOverturned(inv *Invoice) bool {
	return inv.AppealRuled &&
		(inv.AppealBuyerBps != inv.BuyerBps || inv.AppealSellerBps != inv.SellerBps)
}

// sendFromRealm pays `amount` ugnot from the realm's own balance to `to`.
// The realm's balance is the three pools; callers must have already adjusted
// the pool totals before calling (checks-effects-interactions).
func sendFromRealm(cur realm, to address, amount int64) {
	require(amount > 0, "nothing to send")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// sendOptional pays only a positive share. Partial rulings on tiny amounts
// can legitimately floor one side to 0 ugnot; that side simply receives no
// transfer while the other side receives the full net settlement.
func sendOptional(cur realm, to address, amount int64) {
	if amount > 0 {
		sendFromRealm(cur, to, amount)
	}
}

// mustGetInvoice loads an invoice or panics.
func mustGetInvoice(id int64) *Invoice {
	v := invoices.Get(padID(id))
	require(v != nil, "invoice not found")
	return v.(*Invoice)
}

// mustGetAgent loads an agent record or panics.
func mustGetAgent(agent address) *Agent {
	v := agents.Get(string(agent))
	require(v != nil, "agent not found")
	return v.(*Agent)
}

// requireUserCall is the payment guard: only a direct MsgCall from a user
// (EOA) may attach funds. A `maketx run` ephemeral realm or an intermediate
// code realm could otherwise pre-consume the origin-send envelope and leave
// OriginSend() describing a phantom payment.
//
// cur.Previous().IsUserCall() is the WHOLE guard: it is true only when the
// caller's pkgPath is empty, i.e. a direct EOA maketx call — never for a
// `maketx run` ephemeral realm (pkgPath gno.land/e/<addr>/run) or any code
// realm. This is the exact guard the canonical example realms use
// (atomicswap, disperse) and the one gno-src/AGENTS.md mandates.
//
// runtime.AssertOriginCall() was deliberately NOT added: it passes in
// minimal probes but panics ("invalid non-origin call") inside this realm's
// own `gno test` suite — including a test run in isolation — because its
// verdict depends on test-runner frame internals (Frames[0].LastPackage and
// the call-boundary count), which the test harness does not hold stable.
// It would make the paid flows untestable. In production the IsUserCall
// check above already excludes every non-EOA caller, and the realm has no
// exported function aliases, which is the other case AssertOriginCall
// protects against.
func requireUserCall(cur realm) {
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
}

// requireExactSend verifies the attached send envelope carries exactly
// `amount` ugnot — no more, no less.
func requireExactSend(amount int64) {
	sent := unsafe.OriginSend().AmountOf(denom)
	require(sent == amount,
		"wrong amount: sent "+strconv.FormatInt(sent, 10)+
			", expected "+strconv.FormatInt(amount, 10))
}

// appendReceipt logs a payment. Called after the payment's state changes.
func appendReceipt(invoiceID int64, payer, agent address, amount int64) {
	id := nextReceiptID
	nextReceiptID++
	receipts.Set(padID(id), &Receipt{
		ID:        id,
		InvoiceID: invoiceID,
		Payer:     payer,
		Agent:     agent,
		Amount:    amount,
		PaidAt:    nowUnix(),
	})
}

// payInvoiceCommon performs the shared state transition for Pay/PayAsAgent
// once funds/allowance have been verified. Coins never leave the realm here:
// a human payment arrived via the send envelope, an agent payment moves
// allowance pool -> escrow pool. Both are bookkeeping on the same balance.
func payInvoiceCommon(inv *Invoice, payer, agent address) {
	inv.Payer = payer
	inv.Agent = agent
	inv.PaidAt = nowUnix()
	inv.ReleaseAfter = inv.PaidAt + int64(releaseTimeout/time.Second)
	inv.Status = statusPaid
	escrowTotal += inv.Amount
	appendReceipt(inv.ID, payer, agent, inv.Amount)
}

// checkPayable validates the invoice-side preconditions shared by Pay and
// PayAsAgent (before any funds move).
func checkPayable(inv *Invoice, payer address) {
	require(inv.Status == statusCreated, "invoice not payable")
	require(nowUnix() < inv.ExpiresAt, "invoice expired")
	require(payer != inv.Creator, "payer cannot be the creator")
	require(payer != inv.Judge, "payer cannot be the judge")
	require(payer != inv.AppealJudge, "payer cannot be the appeal judge")
}

// releaseTo settles a Paid invoice to the payee in full (no judge, no fee).
func releaseTo(cur realm, inv *Invoice) {
	escrowTotal -= inv.Amount
	inv.Status = statusReleased
	sendFromRealm(cur, inv.Creator, inv.Amount)
}

// ---------------------------------------------------------------------------
// Invoices + escrow
// ---------------------------------------------------------------------------

// CreateInvoice opens a new invoice. The caller becomes Creator (payee).
// Both the first judge and the appeal judge are fixed at creation and must be
// neutral: neither may be the creator, and they must differ from each other.
// expiryHours is 1..720 (30 days max).
func CreateInvoice(cur realm, amount int64, memo string, judge, appealJudge address, expiryHours int64) int64 {
	creator := cur.Previous().Address()
	require(amount > 0, "amount must be positive")
	require(len(memo) <= maxMemoLen, "memo too long")
	require(judge != "", "judge address required")
	require(judge != creator, "judge cannot be the creator")
	require(appealJudge != "", "appeal judge address required")
	require(appealJudge != creator, "appeal judge cannot be the creator")
	require(appealJudge != judge, "appeal judge cannot be the judge")
	require(expiryHours >= 1 && expiryHours <= maxInvoiceExpiryHours,
		"expiryHours out of range (1..720)")

	id := nextInvoiceID
	nextInvoiceID++
	now := nowUnix()
	invoices.Set(padID(id), &Invoice{
		ID:          id,
		Creator:     creator,
		Amount:      amount,
		Memo:        memo,
		Judge:       judge,
		AppealJudge: appealJudge,
		Status:      statusCreated,
		CreatedAt:   now,
		ExpiresAt:   now + expiryHours*3600,
	})
	return id
}

// Pay locks the exact invoice amount in escrow. Attach the amount with
// -send "<amount>ugnot". Funds go to the realm, NOT to the payee.
func Pay(cur realm, id int64) {
	requireUserCall(cur)
	inv := mustGetInvoice(id)
	payer := cur.Previous().Address()
	checkPayable(inv, payer)
	requireExactSend(inv.Amount)
	payInvoiceCommon(inv, payer, "")
}

// PayAsAgent pays an invoice from the caller's pre-funded allowance. No coins
// may be attached (-send must be empty): the money is already in the realm.
func PayAsAgent(cur realm, id int64) {
	requireUserCall(cur)
	require(unsafe.OriginSend().IsZero(), "agent payment takes no new funds")
	agentAddr := cur.Previous().Address()
	ag := mustGetAgent(agentAddr)
	require(!ag.Revoked, "agent revoked")
	require(nowUnix() < ag.Expiry, "agent expired")
	inv := mustGetInvoice(id)
	checkPayable(inv, ag.Owner)
	require(ag.Spent+inv.Amount <= ag.SpendLimit, "spend limit exceeded")
	require(inv.Amount <= ag.Funded-ag.Spent, "insufficient allowance")
	ag.Spent += inv.Amount
	allowanceTotal -= inv.Amount
	payInvoiceCommon(inv, ag.Owner, agentAddr)
}

// ConfirmDelivery releases escrow to the payee in full (no fee — no judge
// was involved). Only the payer may call, only while Paid.
func ConfirmDelivery(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusPaid, "invoice not paid")
	require(cur.Previous().Address() == inv.Payer, "only the payer can confirm delivery")
	releaseTo(cur, inv)
}

// ClaimRelease lets the payee claim escrow after the release timeout passed
// with no dispute. Only the payee may call, only while Paid.
func ClaimRelease(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusPaid, "invoice not paid")
	require(cur.Previous().Address() == inv.Creator, "only the payee can claim release")
	require(nowUnix() >= inv.ReleaseAfter, "release timeout not reached")
	releaseTo(cur, inv)
}

// CancelInvoice cancels an unpaid invoice. Only the creator, only while Created.
func CancelInvoice(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(cur.Previous().Address() == inv.Creator, "only the creator can cancel")
	require(inv.Status == statusCreated, "only an unpaid invoice can be cancelled")
	inv.Status = statusCancelled
}

// ---------------------------------------------------------------------------
// Dispute + bonded judge
// ---------------------------------------------------------------------------

// OpenDispute moves a Paid invoice into dispute. Either party may open it;
// release/refund are blocked until the dispute resolves.
func OpenDispute(cur realm, id int64, reason string) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusPaid, "invoice not paid")
	caller := cur.Previous().Address()
	require(caller == inv.Payer || caller == inv.Creator,
		"only a party to the invoice can dispute")
	require(len(reason) <= maxReasonLen, "reason too long")
	inv.Status = statusDisputed
	inv.DisputedAt = nowUnix()
	inv.Reason = reason
}

// RuleDispute records the first judge's basis-point ruling and locks the
// judge's bond. buyerBps is the payer's share and sellerBps the payee's share
// of the net settlement (amount minus the 1% judge fee); they must sum to
// exactly 10000. Attach the bond with -send "<bond>ugnot",
// bond = max(amount/10, 100000). Funds do not move yet — the 48h appeal
// window runs first.
func RuleDispute(cur realm, id int64, buyerBps, sellerBps int64) {
	requireUserCall(cur)
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(cur.Previous().Address() == inv.Judge, "only the judge can rule")
	require(inv.Ruling == "", "already ruled")
	validateSplit(buyerBps, sellerBps)
	bond := bondFor(inv.Amount)
	requireExactSend(bond)
	inv.BuyerBps = buyerBps
	inv.SellerBps = sellerBps
	inv.Ruling = rulingLabel(buyerBps, sellerBps)
	inv.RuledAt = nowUnix()
	inv.AppealUntil = inv.RuledAt + int64(appealWindow/time.Second)
	inv.JudgeBond = bond
	bondTotal += bond
}

// Appeal opens review by the pre-agreed appeal judge. Either party may file
// inside the first ruling's 48h appeal window. Filing does not move funds or
// slash the first judge yet: the appeal judge has a further 48h review window
// to uphold or overturn the split. If the appeal judge stays silent, the
// appeal lapses and the first ruling becomes executable.
func Appeal(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.Ruling != "", "no ruling to appeal")
	require(!inv.AppealOpened, "appeal already opened")
	require(nowUnix() < inv.AppealUntil, "appeal window closed")
	caller := cur.Previous().Address()
	require(caller == inv.Payer || caller == inv.Creator,
		"only a party to the invoice can appeal")
	inv.AppealOpened = true
	inv.AppealedBy = caller
	inv.AppealedAt = nowUnix()
	inv.AppealRuleUntil = inv.AppealedAt + int64(appealWindow/time.Second)
}

// RuleAppeal records the appeal judge's split and locks the appeal judge's
// bond (same bond formula as the first judge). The appeal split becomes the
// final split. Execution waits a fresh 48h window after the appeal ruling;
// there is no second appeal. If the appeal split differs from the first
// split, ExecuteRuling slashes the first judge's bond 50/50 to the parties.
func RuleAppeal(cur realm, id int64, buyerBps, sellerBps int64) {
	requireUserCall(cur)
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.AppealOpened, "no appeal opened")
	require(!inv.AppealRuled, "appeal already ruled")
	require(nowUnix() < inv.AppealRuleUntil, "appeal review window closed")
	require(cur.Previous().Address() == inv.AppealJudge, "only the appeal judge can rule the appeal")
	validateSplit(buyerBps, sellerBps)
	bond := bondFor(inv.Amount)
	requireExactSend(bond)
	inv.AppealBuyerBps = buyerBps
	inv.AppealSellerBps = sellerBps
	inv.AppealRuled = true
	inv.AppealRuledAt = nowUnix()
	inv.AppealExecuteAt = inv.AppealRuledAt + int64(appealWindow/time.Second)
	inv.AppealJudgeBond = bond
	bondTotal += bond
}

// ExecuteRuling settles the final split after the applicable window:
//   - no appeal: at/after AppealUntil;
//   - appeal opened but appeal judge silent: at/after AppealRuleUntil
//     (the appeal has lapsed and the first split stands);
//   - appeal ruled: at/after AppealExecuteAt (fresh 48h after the appeal
//     ruling).
//
// Anyone may call. The 1% judge fee is taken from the invoice amount first;
// the remaining net settlement is split by bps with all rounding remainder
// to the seller, so buyer + seller + fee == amount exactly. The final ruling
// judge receives their bond back plus the fee. If an appeal overturned the
// first split, the first judge's bond is slashed 50/50 to payer/payee
// (payer floor(bond/2), payee the remainder). If an appeal upheld the split,
// the first judge receives their bond back and the appeal judge receives the
// fee for issuing the final ruling.
func ExecuteRuling(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.Ruling != "", "no ruling to execute")
	now := nowUnix()
	if inv.AppealRuled {
		require(now >= inv.AppealExecuteAt, "appeal execution window still open")
	} else if inv.AppealOpened {
		require(now >= inv.AppealRuleUntil, "appeal review still open")
	} else {
		require(now >= inv.AppealUntil, "appeal window still open")
	}

	buyerBps, sellerBps := finalSplit(inv)
	buyerShare, sellerShare, fee := splitSettlement(inv.Amount, buyerBps, sellerBps)
	firstBond := inv.JudgeBond
	appealBond := inv.AppealJudgeBond
	overturned := appealOverturned(inv)

	escrowTotal -= inv.Amount
	bondTotal -= firstBond + appealBond
	inv.JudgeBond = 0
	inv.AppealJudgeBond = 0
	inv.SettledBuyer = buyerShare
	inv.SettledSeller = sellerShare
	inv.SettledJudgeFee = fee
	if sellerBps == bpsDenominator {
		inv.Status = statusReleased
	} else if buyerBps == bpsDenominator {
		inv.Status = statusRefunded
	} else {
		inv.Status = statusSettled
	}

	// Escrow settlement. A share can be 0 on tiny amounts; skip only the
	// zero transfer, never the accounting.
	sendOptional(cur, inv.Payer, buyerShare)
	sendOptional(cur, inv.Creator, sellerShare)

	if inv.AppealRuled {
		if overturned {
			// Slash the first judge exactly as v1 did on a successful
			// appeal: payer floor(bond/2), payee the remainder.
			sendOptional(cur, inv.Payer, firstBond/2)
			sendOptional(cur, inv.Creator, firstBond-firstBond/2)
		} else {
			sendOptional(cur, inv.Judge, firstBond)
		}
		sendOptional(cur, inv.AppealJudge, appealBond+fee)
	} else {
		sendOptional(cur, inv.Judge, firstBond+fee)
	}
}

// ResolveExpiredDispute refunds a disputed invoice in full when the judge
// never rules within 7 days. Either party may call. No bond exists yet.
func ResolveExpiredDispute(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.Ruling == "", "already ruled")
	require(nowUnix() >= inv.DisputedAt+int64(disputeRuleTimeout/time.Second),
		"judge ruling window still open")
	caller := cur.Previous().Address()
	require(caller == inv.Payer || caller == inv.Creator,
		"only a party to the invoice can resolve")
	escrowTotal -= inv.Amount
	inv.Status = statusRefunded
	sendFromRealm(cur, inv.Payer, inv.Amount)
}

// ---------------------------------------------------------------------------
// Agent registry
// ---------------------------------------------------------------------------

// RegisterAgent registers an agent address under the caller (Owner) with a
// spend limit and expiry. One active registration per agent address.
func RegisterAgent(cur realm, agent address, name string, spendLimit int64, expiryHours int64) {
	owner := cur.Previous().Address()
	require(agent != "", "agent address required")
	require(agent != owner, "agent cannot be the owner")
	require(len(name) > 0, "name required")
	require(len(name) <= maxNameLen, "name too long")
	require(spendLimit > 0, "spend limit must be positive")
	require(expiryHours >= 1 && expiryHours <= maxAgentExpiryHours,
		"expiryHours out of range (1..8760)")
	if v := agents.Get(string(agent)); v != nil {
		existing := v.(*Agent)
		require(existing.Revoked, "agent already registered")
		require(existing.Funded-existing.Spent == 0, "withdraw remaining funds first")
	}
	now := nowUnix()
	agents.Set(string(agent), &Agent{
		Agent:      agent,
		Owner:      owner,
		Name:       name,
		SpendLimit: spendLimit,
		Funded:     0,
		Spent:      0,
		Expiry:     now + expiryHours*3600,
		Revoked:    false,
		CreatedAt:  now,
	})
}

// FundAgent pre-funds an agent's allowance. Attach the amount with
// -send "<amount>ugnot". Funded total can never exceed the spend limit.
func FundAgent(cur realm, agent address, amount int64) {
	requireUserCall(cur)
	ag := mustGetAgent(agent)
	require(cur.Previous().Address() == ag.Owner, "only the owner can fund")
	require(!ag.Revoked, "agent revoked")
	require(nowUnix() < ag.Expiry, "agent expired")
	require(amount > 0, "amount must be positive")
	require(ag.Funded+amount <= ag.SpendLimit, "funding exceeds spend limit")
	requireExactSend(amount)
	ag.Funded += amount
	allowanceTotal += amount
}

// WithdrawAgent returns unspent allowance to the owner.
func WithdrawAgent(cur realm, agent address, amount int64) {
	ag := mustGetAgent(agent)
	require(cur.Previous().Address() == ag.Owner, "only the owner can withdraw")
	require(amount > 0, "amount must be positive")
	require(amount <= ag.Funded-ag.Spent, "insufficient unspent funds")
	ag.Funded -= amount
	allowanceTotal -= amount
	sendFromRealm(cur, ag.Owner, amount)
}

// RevokeAgent instantly disables an agent. Funded balance stays withdrawable.
func RevokeAgent(cur realm, agent address) {
	ag := mustGetAgent(agent)
	require(cur.Previous().Address() == ag.Owner, "only the owner can revoke")
	require(!ag.Revoked, "agent already revoked")
	ag.Revoked = true
}

// ---------------------------------------------------------------------------
// Read-only getters (non-crossing — vm/qeval_json, no wallet needed)
// ---------------------------------------------------------------------------

// GetInvoice returns a copy of one invoice.
func GetInvoice(id int64) Invoice {
	return *mustGetInvoice(id)
}

// GetAgent returns a copy of one agent record.
func GetAgent(agent address) Agent {
	return *mustGetAgent(agent)
}

// GetReceipt returns a copy of one receipt.
func GetReceipt(id int64) Receipt {
	v := receipts.Get(padID(id))
	require(v != nil, "receipt not found")
	return *v.(*Receipt)
}

// clampLimit bounds list sizes for qeval.
func clampLimit(limit int) int {
	if limit <= 0 {
		return 20
	}
	if limit > 100 {
		return 100
	}
	return limit
}

// ListInvoices returns the latest invoices first (highest id first).
func ListInvoices(limit int) []Invoice {
	limit = clampLimit(limit)
	out := make([]Invoice, 0, limit)
	size := invoices.Size()
	if size == 0 {
		return out
	}
	// Offset counts in traversal order: for latest-first, start at 0.
	invoices.ReverseIterateByOffset(0, limit, func(key string, value any) bool {
		out = append(out, *value.(*Invoice))
		return false
	})
	return out
}

// ListAgents returns agent records in address order.
func ListAgents(limit int) []Agent {
	limit = clampLimit(limit)
	out := make([]Agent, 0, limit)
	agents.IterateByOffset(0, limit, func(key string, value any) bool {
		out = append(out, *value.(*Agent))
		return false
	})
	return out
}

// ListReceipts returns the latest receipts first.
func ListReceipts(limit int) []Receipt {
	limit = clampLimit(limit)
	out := make([]Receipt, 0, limit)
	size := receipts.Size()
	if size == 0 {
		return out
	}
	// Offset counts in traversal order: for latest-first, start at 0.
	receipts.ReverseIterateByOffset(0, limit, func(key string, value any) bool {
		out = append(out, *value.(*Receipt))
		return false
	})
	return out
}

// GetStats returns the public dashboard snapshot.
func GetStats() Stats {
	var s Stats
	s.InvoiceCount = int64(nextInvoiceID - 1)
	s.ReceiptCount = int64(nextReceiptID - 1)
	s.AgentCount = int64(agents.Size())
	s.EscrowTotal = escrowTotal
	s.AllowanceTotal = allowanceTotal
	s.BondTotal = bondTotal
	s.RealmBalance = banker.NewReadonlyBanker().GetCoin(realmAddr(), denom)
	invoices.IterateByOffset(0, invoices.Size(), func(key string, value any) bool {
		switch value.(*Invoice).Status {
		case statusPaid:
			s.PaidCount++
		case statusDisputed:
			s.DisputedCount++
		case statusReleased:
			s.ReleasedCount++
		case statusRefunded:
			s.RefundedCount++
		case statusSettled:
			s.SettledCount++
		case statusCancelled:
			s.CancelledCount++
		}
		return false
	})
	return s
}

// GetEscrowBalance returns the realm's live ugnot balance.
func GetEscrowBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(realmAddr(), denom)
}
