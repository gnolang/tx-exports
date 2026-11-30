// Package tavernpay implements TavernPay: invoice + agent escrow on Gno.
//
// Humans create invoices; anyone (human or a registered AI agent acting within
// a pre-funded, revocable spend limit) pays them; funds lock in escrow until
// delivery is confirmed, the release timeout passes, or a bonded judge rules
// on a dispute. See DESIGN-tavernpay.md for the full spec.
//
// Money model: the realm holds exactly three pools of ugnot — escrow
// (Paid/Disputed invoices), agent allowances (funded minus spent), and locked
// judge bonds. Invariant: realm balance == escrowTotal + allowanceTotal +
// bondTotal. Every settlement path moves money between exactly these pools
// and outside addresses, never creating or destroying it.
package tavernpay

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
	pkgPath = "gno.land/r/g12anqc5cfe65ekt6mxne4fae27j6g9j89at7kzd/tavernpay"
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
	statusCancelled = "cancelled"
)

// Rulings.
const (
	rulingRelease = "release"
	rulingRefund  = "refund"
)

// ---------------------------------------------------------------------------
// Types (all fields exported so vm/qeval_json serializes them)
// ---------------------------------------------------------------------------

// Invoice is a bill issued by Creator (the payee) to be paid once.
type Invoice struct {
	ID           int64
	Creator      address // payee
	Payer        address // "" until paid
	Agent        address // "" if paid by a human
	Amount       int64   // ugnot
	Memo         string
	Judge        address // fixed at creation
	Status       string
	Ruling       string // "" | "release" | "refund"
	Reason       string // dispute reason
	CreatedAt    int64  // unix
	ExpiresAt    int64  // unix
	PaidAt       int64  // unix, 0 if unpaid
	ReleaseAfter int64  // unix, 0 if unpaid
	DisputedAt   int64  // unix, 0 if never disputed
	RuledAt      int64  // unix, 0 if never ruled
	AppealUntil  int64  // unix, 0 if never ruled
	JudgeBond    int64  // ugnot locked by the judge, 0 if none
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
	nextInvoiceID  int64 = 1
	nextReceiptID  int64 = 1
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

// sendFromRealm pays `amount` ugnot from the realm's own balance to `to`.
// The realm's balance is the three pools; callers must have already adjusted
// the pool totals before calling (checks-effects-interactions).
func sendFromRealm(cur realm, to address, amount int64) {
	require(amount > 0, "nothing to send")
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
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
// expiryHours is 1..720 (30 days max).
func CreateInvoice(cur realm, amount int64, memo string, judge address, expiryHours int64) int64 {
	creator := cur.Previous().Address()
	require(amount > 0, "amount must be positive")
	require(len(memo) <= maxMemoLen, "memo too long")
	require(judge != "", "judge address required")
	require(judge != creator, "judge cannot be the creator")
	require(expiryHours >= 1 && expiryHours <= maxInvoiceExpiryHours,
		"expiryHours out of range (1..720)")

	id := nextInvoiceID
	nextInvoiceID++
	now := nowUnix()
	invoices.Set(padID(id), &Invoice{
		ID:        id,
		Creator:   creator,
		Amount:    amount,
		Memo:      memo,
		Judge:     judge,
		Status:    statusCreated,
		CreatedAt: now,
		ExpiresAt: now + expiryHours*3600,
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

// RuleDispute records the judge's ruling and locks the judge's bond.
// Attach the bond with -send "<bond>ugnot", bond = max(amount/10, 100000).
// Funds do not move yet — the 48h appeal window runs first.
func RuleDispute(cur realm, id int64, release bool) {
	requireUserCall(cur)
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(cur.Previous().Address() == inv.Judge, "only the judge can rule")
	require(inv.Ruling == "", "already ruled")
	bond := bondFor(inv.Amount)
	requireExactSend(bond)
	if release {
		inv.Ruling = rulingRelease
	} else {
		inv.Ruling = rulingRefund
	}
	inv.RuledAt = nowUnix()
	inv.AppealUntil = inv.RuledAt + int64(appealWindow/time.Second)
	inv.JudgeBond = bond
	bondTotal += bond
}

// Appeal rejects a ruling inside the appeal window: the judge's bond is
// slashed 50/50 to payer and payee, and the full invoice amount is refunded
// to the payer. The judge gets nothing.
func Appeal(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.Ruling != "", "no ruling to appeal")
	require(nowUnix() < inv.AppealUntil, "appeal window closed")
	caller := cur.Previous().Address()
	require(caller == inv.Payer || caller == inv.Creator,
		"only a party to the invoice can appeal")
	bond := inv.JudgeBond
	escrowTotal -= inv.Amount
	bondTotal -= bond
	inv.Status = statusRefunded
	inv.JudgeBond = 0
	// Exact split even when bond is odd: payer gets floor(bond/2),
	// payee gets the remainder.
	sendFromRealm(cur, inv.Payer, inv.Amount+bond/2)
	sendFromRealm(cur, inv.Creator, bond-bond/2)
}

// ExecuteRuling executes an unappealed ruling after the appeal window.
// Anyone may call. The judge gets their bond back + a 1% fee taken from the
// settlement; the other side gets the amount minus the fee.
func ExecuteRuling(cur realm, id int64) {
	inv := mustGetInvoice(id)
	require(inv.Status == statusDisputed, "invoice not disputed")
	require(inv.Ruling != "", "no ruling to execute")
	require(nowUnix() >= inv.AppealUntil, "appeal window still open")
	fee := judgeFee(inv.Amount)
	bond := inv.JudgeBond
	escrowTotal -= inv.Amount
	bondTotal -= bond
	inv.JudgeBond = 0
	if inv.Ruling == rulingRelease {
		inv.Status = statusReleased
		sendFromRealm(cur, inv.Creator, inv.Amount-fee)
	} else {
		inv.Status = statusRefunded
		sendFromRealm(cur, inv.Payer, inv.Amount-fee)
	}
	sendFromRealm(cur, inv.Judge, bond+fee)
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
