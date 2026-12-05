// Package tavernescrow is an invoice and milestone-escrow realm for Gno.land.
//
// A payee writes an invoice split into milestones. The payer funds the whole
// invoice in GNOT. The realm holds the money and pays each milestone out only
// when the payer approves it, or when the payer stays silent for seven days
// after the payee marked it delivered. If the payee misses the deadline the
// payer can take back every milestone that was never delivered. There is no
// owner, no admin key, no fee and no upgrade path: the rules are the code.
package tavernescrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

func now() int64 { return time.Now().Unix() }

func caller(cur realm) address { return cur.Previous().Address() }

func mustGet(id int) *Invoice {
	v := invoices.Get(pad(id))
	if v == nil {
		panic("no such invoice: " + strconv.Itoa(id))
	}
	return v.(*Invoice)
}

func mustMilestone(inv *Invoice, idx int) *Milestone {
	if idx < 1 || idx > len(inv.Milestones) {
		panic("milestone number must be between 1 and " + strconv.Itoa(len(inv.Milestones)))
	}
	return inv.Milestones[idx-1]
}

func record(inv *Invoice, who address, text, detail string) {
	inv.Log = append(inv.Log, &Entry{At: now(), Who: who, Text: text, Detail: detail})
}

func index(a address, id int) {
	var ids []int
	if v := byParty.Get(a.String()); v != nil {
		ids = v.([]int)
	}
	byParty.Set(a.String(), append(ids, id))
}

func funded(inv *Invoice) bool { return inv.FundedAt != 0 }

// held returns the ugnot still escrowed for an invoice.
func held(inv *Invoice) int64 {
	var h int64
	if !funded(inv) {
		return 0
	}
	for _, m := range inv.Milestones {
		if m.State == MilestonePending || m.State == MilestoneDelivered {
			h += m.Amount
		}
	}
	return h
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func emit(kind string, inv *Invoice, extra ...string) {
	attrs := []string{"invoice", strconv.Itoa(inv.ID)}
	attrs = append(attrs, extra...)
	chain.Emit(kind, attrs...)
}

// CreateInvoice opens an invoice. The caller becomes the payee.
//
// milestones is a list written as "Title:amount|Title:amount" with amounts in
// whole ugnot (1 GNOT = 1000000 ugnot). termDays is how many days the payee
// has to deliver once the payer has funded the invoice. It returns the id.
func CreateInvoice(cur realm, payer address, title, note, milestones string, termDays int64) int {
	payee := caller(cur)
	if !payer.IsValid() {
		panic("payer is not a valid address")
	}
	if payer == payee {
		panic("payer and payee must be different addresses")
	}
	title = clean(title)
	note = clean(note)
	if title == "" || len(title) > maxTitleLen {
		panic("title must be 1 to " + strconv.Itoa(maxTitleLen) + " characters")
	}
	if len(note) > maxNoteLen {
		panic("note is longer than " + strconv.Itoa(maxNoteLen) + " characters")
	}
	if termDays < minTermDays || termDays > maxTermDays {
		panic("termDays must be between 1 and 365")
	}
	ms := parseMilestones(milestones)

	inv := &Invoice{
		ID:         nextID,
		Payee:      payee,
		Payer:      payer,
		Title:      title,
		Note:       note,
		Milestones: ms,
		Total:      sumMilestones(ms),
		TermDays:   termDays,
		CreatedAt:  now(),
	}
	nextID++
	invoices.Set(pad(inv.ID), inv)
	index(payee, inv.ID)
	index(payer, inv.ID)
	record(inv, payee, "Invoice created for "+gnot(inv.Total)+" in "+strconv.Itoa(len(ms))+" milestones", "")
	emit("InvoiceCreated", inv, "payee", payee.String(), "payer", payer.String(), "total", strconv.FormatInt(inv.Total, 10))
	return inv.ID
}

// Fund escrows the whole invoice. Only the payer can call it, and the amount
// sent with the call must equal the invoice total exactly, in ugnot.
func Fund(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("fund must be called directly by the payer's account")
	}
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payer {
		panic("only the payer can fund this invoice")
	}
	if inv.Cancelled {
		panic("invoice was cancelled")
	}
	if funded(inv) {
		panic("invoice is already funded")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != inv.Total {
		panic("send exactly " + strconv.FormatInt(inv.Total, 10) + denom + " with this call")
	}
	t := now()
	inv.FundedAt = t
	inv.Deadline = t + inv.TermDays*86400
	record(inv, who, "Funded "+gnot(inv.Total)+" into escrow, deadline "+stamp(inv.Deadline), "")
	emit("InvoiceFunded", inv, "amount", strconv.FormatInt(inv.Total, 10))
}

// Deliver marks a milestone as delivered. Only the payee can call it. The
// payer then has seven days to approve or reject it.
func Deliver(cur realm, id int, milestone int, note string) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payee {
		panic("only the payee can deliver a milestone")
	}
	if !funded(inv) || inv.Cancelled {
		panic("invoice is not active")
	}
	m := mustMilestone(inv, milestone)
	if m.State != MilestonePending {
		panic("milestone is not waiting for delivery")
	}
	note = clean(note)
	if len(note) > maxNoteLen {
		panic("note is longer than " + strconv.Itoa(maxNoteLen) + " characters")
	}
	m.State = MilestoneDelivered
	m.DeliveredAt = now()
	m.Note = note
	record(inv, who, "Delivered milestone "+strconv.Itoa(milestone), m.Title)
	emit("MilestoneDelivered", inv, "milestone", strconv.Itoa(milestone))
}

// Approve releases a delivered milestone to the payee. Only the payer can call it.
func Approve(cur realm, id int, milestone int) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payer {
		panic("only the payer can approve a milestone")
	}
	m := mustMilestone(inv, milestone)
	if m.State != MilestoneDelivered {
		panic("milestone has not been delivered")
	}
	release(cur, inv, m, milestone, who, "Approved and released milestone ")
}

// Reject sends a delivered milestone back for rework with a reason. Only the
// payer can call it, only inside the seven day review window, and a milestone
// can be rejected at most three times.
func Reject(cur realm, id int, milestone int, reason string) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payer {
		panic("only the payer can reject a milestone")
	}
	m := mustMilestone(inv, milestone)
	if m.State != MilestoneDelivered {
		panic("milestone has not been delivered")
	}
	if now() >= m.DeliveredAt+reviewWindowSecs {
		panic("the review window has closed, the payee can now claim this milestone")
	}
	if m.Rejections >= maxRejections {
		panic("this milestone was already rejected " + strconv.Itoa(maxRejections) + " times, approve it or let the review window run out")
	}
	reason = clean(reason)
	if reason == "" || len(reason) > maxNoteLen {
		panic("give a reason of 1 to " + strconv.Itoa(maxNoteLen) + " characters")
	}
	m.State = MilestonePending
	m.Rejections++
	m.DeliveredAt = 0
	m.Note = reason
	record(inv, who, "Sent milestone "+strconv.Itoa(milestone)+" back", reason)
	emit("MilestoneRejected", inv, "milestone", strconv.Itoa(milestone))
}

// Claim lets the payee collect a delivered milestone when the payer has not
// answered within seven days. Only the payee can call it.
func Claim(cur realm, id int, milestone int) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payee {
		panic("only the payee can claim a milestone")
	}
	m := mustMilestone(inv, milestone)
	if m.State != MilestoneDelivered {
		panic("milestone has not been delivered")
	}
	if now() < m.DeliveredAt+reviewWindowSecs {
		panic("the payer still has until " + stamp(m.DeliveredAt+reviewWindowSecs) + " to review")
	}
	release(cur, inv, m, milestone, who, "Payer did not respond in 7 days, payee claimed milestone ")
}

func release(cur realm, inv *Invoice, m *Milestone, n int, who address, text string) {
	// State first, coins last.
	m.State = MilestoneReleased
	m.SettledAt = now()
	totalPaid += m.Amount
	record(inv, who, text+strconv.Itoa(n)+" ("+gnot(m.Amount)+")", m.Title)
	emit("MilestoneReleased", inv, "milestone", strconv.Itoa(n), "amount", strconv.FormatInt(m.Amount, 10))
	pay(cur, inv.Payee, m.Amount)
}

// Refund returns every milestone that was never delivered to the payer once
// the deadline has passed. Delivered milestones stay with the review process.
// Only the payer can call it.
func Refund(cur realm, id int) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payer {
		panic("only the payer can ask for a refund")
	}
	if !funded(inv) || inv.Cancelled {
		panic("invoice is not active")
	}
	if now() <= inv.Deadline {
		panic("the payee still has until " + stamp(inv.Deadline))
	}
	var back int64
	count := 0
	for _, m := range inv.Milestones {
		if m.State == MilestonePending {
			m.State = MilestoneRefunded
			m.SettledAt = now()
			back += m.Amount
			count++
		}
	}
	if back == 0 {
		panic("nothing to refund: every open milestone has been delivered")
	}
	totalBack += back
	record(inv, who, "Deadline passed, refunded "+strconv.Itoa(count)+" undelivered milestones ("+gnot(back)+")", "")
	emit("InvoiceRefunded", inv, "amount", strconv.FormatInt(back, 10))
	pay(cur, inv.Payer, back)
}

// Cancel closes an invoice. Before funding, either side can cancel. After
// funding only the payee can cancel, which refunds all unreleased milestones
// to the payer.
func Cancel(cur realm, id int) {
	inv := mustGet(id)
	who := caller(cur)
	if who != inv.Payee && who != inv.Payer {
		panic("only the payee or the payer can cancel")
	}
	if inv.Cancelled {
		panic("invoice was already cancelled")
	}
	if !funded(inv) {
		inv.Cancelled = true
		record(inv, who, "Cancelled before funding", "")
		emit("InvoiceCancelled", inv)
		return
	}
	if who != inv.Payee {
		panic("a funded invoice can only be cancelled by the payee, the payer can use Refund after the deadline")
	}
	var back int64
	for _, m := range inv.Milestones {
		if m.State == MilestonePending || m.State == MilestoneDelivered {
			m.State = MilestoneRefunded
			m.SettledAt = now()
			back += m.Amount
		}
	}
	inv.Cancelled = true
	totalBack += back
	record(inv, who, "Cancelled by the payee, refunded "+gnot(back)+" to the payer", "")
	emit("InvoiceCancelled", inv, "refunded", strconv.FormatInt(back, 10))
	if back > 0 {
		pay(cur, inv.Payer, back)
	}
}

// Escrowed reports the ugnot currently held for one invoice.
func Escrowed(id int) int64 { return held(mustGet(id)) }

// InvoiceCount reports how many invoices exist.
func InvoiceCount() int { return nextID - 1 }

var _ = strings.TrimSpace
