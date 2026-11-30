package hisaab

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

// Status is where an entry stands between the two people.
type Status int

const (
	Pending   Status = iota // recorded by the creditor, waiting for the debtor
	Confirmed               // debtor agreed; counts toward balances
	Disputed                // debtor said no; does not count
	Settled                 // fully paid back
	Cancelled               // creditor withdrew or waived what was left
)

func (s Status) String() string {
	switch s {
	case Pending:
		return "pending"
	case Confirmed:
		return "confirmed"
	case Disputed:
		return "disputed"
	case Settled:
		return "settled"
	case Cancelled:
		return "cancelled"
	}
	return "unknown"
}

const maxNote = 140

// Entry is one IOU: Debtor owes Creditor Amount paise.
type Entry struct {
	ID       uint64
	Creditor address
	Debtor   address
	Amount   int64 // paise
	Paid     int64 // paise already settled
	Claimed  int64 // paise the debtor says they paid, waiting for the creditor
	Note     string
	Status   Status
	Reason   string // last dispute or rejection reason
	Created  int64  // block height
	History  []string
}

// Outstanding is what is still owed on a confirmed entry.
func (e *Entry) Outstanding() int64 {
	if e.Status != Confirmed {
		return 0
	}
	return e.Amount - e.Paid
}

var (
	ErrSelf          = errors.New("hisaab: you cannot record a debt against yourself")
	ErrBadAddress    = errors.New("hisaab: invalid address")
	ErrNoteTooLong   = errors.New("hisaab: note is longer than 140 characters")
	ErrNotFound      = errors.New("hisaab: no entry with that id")
	ErrNotDebtor     = errors.New("hisaab: only the debtor can do this")
	ErrNotCreditor   = errors.New("hisaab: only the creditor can do this")
	ErrNotParty      = errors.New("hisaab: only the two people on this entry can do this")
	ErrNotPending    = errors.New("hisaab: entry is not pending")
	ErrNotConfirmed  = errors.New("hisaab: entry is not confirmed")
	ErrClosed        = errors.New("hisaab: entry is already settled or cancelled")
	ErrTooMuch       = errors.New("hisaab: that is more than what is still owed")
	ErrClaimOpen     = errors.New("hisaab: a payment claim is already waiting for the creditor")
	ErrNoClaim       = errors.New("hisaab: there is no payment claim to act on")
	ErrReasonMissing = errors.New("hisaab: please give a short reason")
)

var (
	entries = avl.NewTree() // padded id -> *Entry
	byAddr  = avl.NewTree() // address -> []uint64
	lastID  uint64
)

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func getEntry(id uint64) (*Entry, error) {
	v := entries.Get(idKey(id))
	if v == nil {
		return nil, ErrNotFound
	}
	return v.(*Entry), nil
}

func idsFor(a address) []uint64 {
	v := byAddr.Get(a.String())
	if v == nil {
		return nil
	}
	return v.([]uint64)
}

func index(a address, id uint64) {
	byAddr.Set(a.String(), append(idsFor(a), id))
}

func stamp() string {
	return time.Now().UTC().Format("2006-01-02 15:04") + " UTC"
}

func (e *Entry) log(line string) {
	e.History = append(e.History, stamp()+" · "+line)
}

func cleanText(s string) string {
	s = strings.TrimSpace(s)
	// keep the markdown tables intact
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

// The functions below hold the rules. The exported crossing functions in
// hisaab.gno only work out who the caller is and pass it in.

func record(caller, debtor address, amount, note string) (uint64, error) {
	if !debtor.IsValid() {
		return 0, ErrBadAddress
	}
	if caller == debtor {
		return 0, ErrSelf
	}
	paise, err := parseAmount(amount)
	if err != nil {
		return 0, err
	}
	note = cleanText(note)
	if len(note) > maxNote {
		return 0, ErrNoteTooLong
	}
	lastID++
	e := &Entry{
		ID:       lastID,
		Creditor: caller,
		Debtor:   debtor,
		Amount:   paise,
		Note:     note,
		Status:   Pending,
		Created:  runtime.ChainHeight(),
	}
	e.log("recorded " + formatAmount(paise) + " by creditor")
	entries.Set(idKey(e.ID), e)
	index(caller, e.ID)
	index(debtor, e.ID)
	chain.Emit("Recorded", "id", strconv.FormatUint(e.ID, 10), "creditor", caller.String(), "debtor", debtor.String(), "paise", strconv.FormatInt(paise, 10))
	return e.ID, nil
}

func confirm(caller address, id uint64) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Debtor {
		return ErrNotDebtor
	}
	if e.Status != Pending {
		return ErrNotPending
	}
	e.Status = Confirmed
	e.Reason = ""
	e.log("confirmed by debtor")
	chain.Emit("Confirmed", "id", strconv.FormatUint(id, 10))
	return nil
}

func dispute(caller address, id uint64, reason string) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Debtor {
		return ErrNotDebtor
	}
	if e.Status != Pending {
		return ErrNotPending
	}
	reason = cleanText(reason)
	if reason == "" {
		return ErrReasonMissing
	}
	if len(reason) > maxNote {
		return ErrNoteTooLong
	}
	e.Status = Disputed
	e.Reason = reason
	e.log("disputed by debtor: " + reason)
	chain.Emit("Disputed", "id", strconv.FormatUint(id, 10))
	return nil
}

// cancel lets the creditor withdraw an entry, or waive what is left of a
// confirmed one. The debtor can never cancel a debt.
func cancel(caller address, id uint64) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Creditor {
		return ErrNotCreditor
	}
	if e.Status == Settled || e.Status == Cancelled {
		return ErrClosed
	}
	if e.Status == Confirmed {
		e.log("creditor waived the remaining " + formatAmount(e.Amount-e.Paid))
	} else {
		e.log("cancelled by creditor")
	}
	e.Status = Cancelled
	e.Claimed = 0
	chain.Emit("Cancelled", "id", strconv.FormatUint(id, 10))
	return nil
}

// settle records a repayment. From the creditor it is final ("I got it").
// From the debtor it is a claim ("I paid") that the creditor accepts or rejects.
func settle(caller address, id uint64, amount string) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Creditor && caller != e.Debtor {
		return ErrNotParty
	}
	if e.Status != Confirmed {
		if e.Status == Settled || e.Status == Cancelled {
			return ErrClosed
		}
		return ErrNotConfirmed
	}
	paise, err := parseAmount(amount)
	if err != nil {
		return err
	}
	left := e.Amount - e.Paid
	if caller == e.Creditor {
		if paise > left {
			return ErrTooMuch
		}
		applyPayment(e, paise, "creditor marked "+formatAmount(paise)+" received")
		// a claim bigger than what is now left can no longer be accepted
		if e.Claimed > e.Amount-e.Paid {
			e.Claimed = 0
		}
		return nil
	}
	if e.Claimed > 0 {
		return ErrClaimOpen
	}
	if paise > left {
		return ErrTooMuch
	}
	e.Claimed = paise
	e.log("debtor says they paid " + formatAmount(paise) + ", waiting for creditor")
	chain.Emit("PaymentClaimed", "id", strconv.FormatUint(id, 10), "paise", strconv.FormatInt(paise, 10))
	return nil
}

func acceptPayment(caller address, id uint64) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Creditor {
		return ErrNotCreditor
	}
	if e.Claimed == 0 || e.Status != Confirmed {
		return ErrNoClaim
	}
	p := e.Claimed
	e.Claimed = 0
	applyPayment(e, p, "creditor accepted "+formatAmount(p))
	return nil
}

func rejectPayment(caller address, id uint64, reason string) error {
	e, err := getEntry(id)
	if err != nil {
		return err
	}
	if caller != e.Creditor {
		return ErrNotCreditor
	}
	if e.Claimed == 0 || e.Status != Confirmed {
		return ErrNoClaim
	}
	reason = cleanText(reason)
	if reason == "" {
		return ErrReasonMissing
	}
	if len(reason) > maxNote {
		return ErrNoteTooLong
	}
	e.log("creditor rejected the " + formatAmount(e.Claimed) + " claim: " + reason)
	e.Claimed = 0
	e.Reason = reason
	chain.Emit("PaymentRejected", "id", strconv.FormatUint(id, 10))
	return nil
}

func applyPayment(e *Entry, paise int64, line string) {
	e.Paid += paise
	e.log(line)
	if e.Paid == e.Amount {
		e.Status = Settled
		e.log("fully settled")
	}
	chain.Emit("Settled", "id", strconv.FormatUint(e.ID, 10), "paise", strconv.FormatInt(paise, 10), "paid", strconv.FormatInt(e.Paid, 10))
}

// Balance is the confirmed, unpaid money between one address and the rest.
type Balance struct {
	OwedToMe int64 // others owe this address
	IOwe     int64 // this address owes others
}

func (b Balance) Net() int64 { return b.OwedToMe - b.IOwe }

// balanceOf sums confirmed outstanding amounts and, per counterparty, the net
// (positive: they owe me, negative: I owe them).
func balanceOf(a address) (Balance, *avl.Tree) {
	var b Balance
	perPeer := avl.NewTree()
	for _, id := range idsFor(a) {
		e, _ := getEntry(id)
		out := e.Outstanding()
		if out == 0 {
			continue
		}
		peer := e.Debtor
		delta := out
		if e.Debtor == a {
			peer = e.Creditor
			delta = -out
			b.IOwe += out
		} else {
			b.OwedToMe += out
		}
		cur := int64(0)
		if v := perPeer.Get(peer.String()); v != nil {
			cur = v.(int64)
		}
		perPeer.Set(peer.String(), cur+delta)
	}
	return b, perPeer
}

// pairNet returns how much b owes a across all confirmed entries (negative
// if a owes b), plus the entries between them, oldest first.
func pairNet(a, b address) (int64, []*Entry) {
	var net int64
	var list []*Entry
	for _, id := range idsFor(a) {
		e, _ := getEntry(id)
		if !(e.Creditor == a && e.Debtor == b) && !(e.Creditor == b && e.Debtor == a) {
			continue
		}
		list = append(list, e)
		if e.Creditor == a {
			net += e.Outstanding()
		} else {
			net -= e.Outstanding()
		}
	}
	return net, list
}
