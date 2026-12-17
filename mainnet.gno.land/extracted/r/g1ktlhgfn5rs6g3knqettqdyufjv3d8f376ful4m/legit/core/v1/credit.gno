package core

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/codeproof/v1"
	"gno.land/p/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/legitscore/v1"
	"gno.land/r/g1ktlhgfn5rs6g3knqettqdyufjv3d8f376ful4m/legit/registry/v1"
)

const (
	LinePending = "pending" // waiting for the borrower to accept the terms
	LineActive  = "active"
	LineClosed  = "closed" // no new advances; what is owed can still be repaid

	maxOpenAdvances = 20
	maxLines        = 20
	maxTerm         = 366 * 86400
)

// CreditLine is supplier-funded inventory credit. Advances are goods, not coins.
type CreditLine struct {
	ID          string
	Lender      address
	Borrower    address
	Limit       int64
	Outstanding int64
	TermSeconds int64
	Status      string
	First       int // oldest unpaid advance
	Next        int // next advance number
}

type OpenAdvance struct {
	ReceiptID string
	Remaining int64
	Due       int64 // unix seconds
}

type CreditStat struct {
	OnTime int
	Late   int
}

var (
	lines         = bptree.NewBPTreeN(fanout) // pad(seq) -> CreditLine
	lineSeq       int
	advances      = bptree.NewBPTreeN(fanout) // lineID|pad(n) -> OpenAdvance
	borrowerLines = bptree.NewBPTreeN(fanout) // borrower|lineID -> true, while open or owing
	creditStats   = bptree.NewBPTreeN(fanout) // borrower -> CreditStat
)

func lineKey(id string) (string, bool) {
	if len(id) < 2 || id[0] != 'L' {
		return "", false
	}
	n, err := strconv.Atoi(id[1:])
	if err != nil || n < 1 {
		return "", false
	}
	return pad(n), true
}

func getLine(id string) (CreditLine, bool) {
	k, ok := lineKey(id)
	if !ok {
		return CreditLine{}, false
	}
	v := lines.Get(k)
	if v == nil {
		return CreditLine{}, false
	}
	return v.(CreditLine), true
}

func mustLine(id string) CreditLine {
	l, ok := getLine(id)
	if !ok {
		fail("UNKNOWN_LINE")
	}
	return l
}

// setLine stores the line and drops it from the borrower's index once it is closed and settled.
func setLine(l CreditLine) {
	k, _ := lineKey(l.ID)
	lines.Set(k, l)
	if l.Status == LineClosed && l.Outstanding == 0 {
		borrowerLines.Remove(string(l.Borrower) + "|" + l.ID)
	}
}

func creditStat(a address) CreditStat {
	if v := creditStats.Get(string(a)); v != nil {
		return v.(CreditStat)
	}
	return CreditStat{}
}

func isLender(a address) bool {
	return registry.IsIssuer(a, registry.KindSupplier) || registry.IsIssuer(a, registry.KindMaker)
}

// OpenLine offers a credit line. It is unusable until the borrower accepts it, so a
// lender cannot record debts against a dealer who never agreed.
// @auth supplier or maker
func OpenLine(cur realm, borrowerOutlet address, limitUgnot, termSeconds int64) string {
	by := caller(cur)
	if !isLender(by) {
		fail("NOT_ALLOWED")
	}
	if !registry.IsOutlet(borrowerOutlet) {
		fail("BAD_BORROWER")
	}
	if limitUgnot <= 0 {
		fail("BAD_AMOUNT")
	}
	if termSeconds < 1 || termSeconds > maxTerm {
		fail("BAD_TERM")
	}
	lineSeq++
	l := CreditLine{ID: "L" + strconv.Itoa(lineSeq), Lender: by, Borrower: borrowerOutlet,
		Limit: limitUgnot, TermSeconds: termSeconds, Status: LinePending}
	setLine(l)
	chain.Emit("LineOpened", "id", l.ID, "lender", string(by), "borrower", string(borrowerOutlet))
	return l.ID
}

// AcceptLine is the borrower agreeing to the line's current limit and term.
// @auth the line's borrower
func AcceptLine(cur realm, lineID string) {
	l := mustLine(lineID)
	if caller(cur) != l.Borrower || !registry.IsOutlet(l.Borrower) {
		fail("NOT_ALLOWED")
	}
	if l.Status != LinePending {
		fail("NOT_PENDING")
	}
	key := string(l.Borrower) + "|" + l.ID
	if !borrowerLines.Has(key) && countLines(l.Borrower) >= maxLines {
		fail("TOO_MANY_LINES")
	}
	borrowerLines.Set(key, true)
	l.Status = LineActive
	setLine(l)
	chain.Emit("LineAccepted", "id", l.ID)
}

func countLines(borrower address) int {
	n := 0
	borrowerLines.Iterate(string(borrower)+"|", string(borrower)+"}", func(k string, v any) bool {
		n++
		return false // bounded by maxLines
	})
	return n
}

// Advance records goods supplied on credit. No coins move. Returns the receipt id.
// @auth the line's lender
func Advance(cur realm, lineID string, amountUgnot int64, purposeHash string) string {
	l := mustLine(lineID)
	if caller(cur) != l.Lender || !isLender(l.Lender) {
		fail("NOT_ALLOWED")
	}
	if l.Status != LineActive {
		fail("NOT_ACTIVE")
	}
	if !registry.IsOutlet(l.Borrower) {
		fail("BAD_BORROWER")
	}
	if !codeproof.IsHashHex(purposeHash) {
		fail("BAD_HASH")
	}
	if amountUgnot <= 0 {
		fail("BAD_AMOUNT")
	}
	if amountUgnot > l.Limit-l.Outstanding { // subtraction form cannot overflow
		fail("OVER_LIMIT")
	}
	if l.Next-l.First >= maxOpenAdvances {
		fail("TOO_MANY_ADVANCES")
	}
	id := addReceipt(Receipt{
		Kind: KindAdvance, Settlement: SettleAttested, Issuer: l.Lender, Amount: amountUgnot, Denom: "ugnot",
		Label: "goods on credit", PurposeHash: purposeHash, Ref: l.ID, Zone: registry.ZoneOf(l.Borrower),
	})
	advances.Set(l.ID+"|"+pad(l.Next), OpenAdvance{ReceiptID: id, Remaining: amountUgnot, Due: now() + l.TermSeconds})
	l.Next++
	l.Outstanding += amountUgnot
	setLine(l)
	return id
}

// Repay settles part or all of the balance, oldest advance first, and forwards the
// coins to the lender's payee. The receipt is "late" if any part pays an overdue advance.
// @auth the line's borrower
// @payable
func Repay(cur realm, lineID string) string {
	requireDirectUser(cur)
	l := mustLine(lineID)
	if caller(cur) != l.Borrower {
		fail("NOT_ALLOWED")
	}
	sent := unsafe.OriginSend()
	amt := sent.AmountOf("ugnot")
	if len(sent) != 1 || amt <= 0 || amt > l.Outstanding {
		fail("WRONG_AMOUNT")
	}
	payee := PayeeOf(l.Lender)
	if payee == "" {
		fail("NO_PAYEE")
	}
	left, late, link := amt, false, ""
	for left > 0 { // at most maxOpenAdvances rounds
		key := l.ID + "|" + pad(l.First)
		a := advances.Get(key).(OpenAdvance)
		if link == "" {
			link = a.ReceiptID
		}
		if now() > a.Due {
			late = true
		}
		if left < a.Remaining {
			a.Remaining -= left
			left = 0
			advances.Set(key, a)
			break
		}
		left -= a.Remaining
		advances.Remove(key)
		l.First++
	}
	l.Outstanding -= amt
	setLine(l)
	st := creditStat(l.Borrower)
	label := "on time"
	if late {
		label = "late"
		st.Late++
	} else {
		st.OnTime++
	}
	creditStats.Set(string(l.Borrower), st)
	id := addReceipt(Receipt{
		Kind: KindRepayment, Settlement: SettleOnchain, Issuer: l.Lender, PayerAddr: l.Borrower,
		Amount: amt, Denom: "ugnot", Label: label, Ref: l.ID, Zone: registry.ZoneOf(l.Borrower), Links: link,
	})
	forward(cur, payee, amt)
	return id
}

// SetLimit changes the limit. Raising it needs the borrower to accept again.
// @auth the line's lender
func SetLimit(cur realm, lineID string, limitUgnot int64) {
	l := mustLine(lineID)
	if caller(cur) != l.Lender {
		fail("NOT_ALLOWED")
	}
	if l.Status == LineClosed {
		fail("NOT_ACTIVE")
	}
	if limitUgnot <= 0 {
		fail("BAD_AMOUNT")
	}
	if limitUgnot > l.Limit {
		l.Status = LinePending
	}
	l.Limit = limitUgnot
	setLine(l)
	chain.Emit("LineLimit", "id", l.ID, "limit", strconv.FormatInt(limitUgnot, 10))
}

// CloseLine stops new advances. Any balance can still be repaid.
// @auth the line's lender
func CloseLine(cur realm, lineID string) {
	l := mustLine(lineID)
	if caller(cur) != l.Lender {
		fail("NOT_ALLOWED")
	}
	if l.Status == LineClosed {
		fail("NOT_ACTIVE")
	}
	l.Status = LineClosed
	setLine(l)
	chain.Emit("LineClosed", "id", l.ID)
}

// ---------- credit reads ----------

// Line returns "lender|borrower|limit|outstanding|termSeconds|status", or "".
// @public
func Line(id string) string {
	l, ok := getLine(id)
	if !ok {
		return ""
	}
	return ufmt.Sprintf("%s|%s|%d|%d|%d|%s", string(l.Lender), string(l.Borrower), l.Limit, l.Outstanding, l.TermSeconds, l.Status)
}

// overdue counts unpaid advances past their due time and sums what is still owed on them
// (at most maxLines*maxOpenAdvances checks).
func overdue(borrower address) (n int, owed int64) {
	borrowerLines.Iterate(string(borrower)+"|", string(borrower)+"}", func(k string, v any) bool {
		l, _ := getLine(k[len(string(borrower))+1:])
		for i := l.First; i < l.Next; i++ {
			a := advances.Get(l.ID + "|" + pad(i)).(OpenAdvance)
			if now() > a.Due {
				n++
				owed += a.Remaining
			}
		}
		return false
	})
	return n, owed
}

// Stats returns the raw history behind the score.
// @public
func Stats(addr address) (sold, clones, paid, refunds, onTime, late, disputes, selfDealing int) {
	o, s, c := getStat(addr), issuerStat(addr), creditStat(addr)
	return o.Sold, o.Clones, s.Paid, s.Refunds, c.OnTime, c.Late, s.Disputes, s.SelfDeal
}

// Eligibility summarises a dealer for lenders: overdue advances and the ugnot still owed
// on them, clones, disputes, refund ratio and self-dealing. Reviews live in the social realm, so this
// score treats them as neutral. It informs a decision; it never approves credit.
// @public
func Eligibility(borrower address) string {
	sold, clones, paid, refunds, onTime, late, disputes, self := Stats(borrower)
	n, owed := overdue(borrower)
	return ufmt.Sprintf("score=%d|overdue=%d|overdueUgnot=%d|clones=%d|disputes=%d|refundRatio=%d%%|selfDealing=%d",
		legitscore.Score(sold, clones, paid, refunds, onTime, late, 0, 0, disputes, self),
		n, owed, clones, disputes, legitscore.RefundPercent(refunds, paid), self)
}

// RiskFlags lists a dealer's risks, or "NONE".
// @public
func RiskFlags(borrower address) string {
	_, clones, paid, refunds, _, _, disputes, self := Stats(borrower)
	n, _ := overdue(borrower)
	return legitscore.RiskFlags(n, clones, disputes, refunds, paid, self)
}
