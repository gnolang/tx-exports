package roundtab

import (
	"chain/runtime/unsafe"
	"errors"
	"strings"
	"time"
)

// ProposeSettlement is how a member records that they paid another member.
// The payer's net does not change until the receiver confirms it, so a debt
// cannot be cleared by writing it off.
func ProposeSettlement(cur realm, tabID int, to string, amount int64, note string) (int, error) {
	caller := unsafe.PreviousRealm().Address()
	t := tabByID(tabID)
	if t == nil {
		return 0, errNoTab
	}
	if t.Closed {
		return 0, errTabClosed
	}
	self := memberOf(t, caller)
	if self == nil {
		return 0, errNotMember
	}
	if amount <= 0 {
		return 0, errBadAmount
	}
	if amount > maxAmount {
		return 0, errAmountTooBig
	}
	note = strings.TrimSpace(note)
	if len(note) > 120 {
		return 0, errBadNote
	}
	toAddr, err := parseAddr(to)
	if err != nil {
		return 0, err
	}
	if toAddr == caller {
		return 0, errors.New("you cannot pay yourself")
	}
	toMember := memberOf(t, toAddr)
	if toMember == nil {
		return 0, errors.New("receiver is not a member of this tab")
	}
	if toMember.Net <= 0 {
		return 0, errors.New("receiver is not owed anything on this tab; pay someone with a balance to settle")
	}
	if self.Net >= 0 {
		return 0, errors.New("you do not owe anything on this tab")
	}
	if amount > -self.Net {
		return 0, errOverpay
	}
	for _, s := range t.Settlements {
		if s.Status == StatusPending && s.From == caller && s.To == toAddr {
			return 0, errors.New("a settlement from you to this member is already pending")
		}
	}

	s := &Settlement{
		ID:        nextSettlementID,
		From:      caller,
		To:        toAddr,
		Amount:    amount,
		Note:      note,
		Status:    StatusPending,
		CreatedAt: time.Now(),
	}
	nextSettlementID++
	t.Settlements = append(t.Settlements, s)
	return s.ID, nil
}

// ConfirmSettlement is called by the receiver once the money has actually
// arrived. Only this call moves the ledger.
func ConfirmSettlement(cur realm, settlementID int) error {
	caller := unsafe.PreviousRealm().Address()
	t, s := findSettlement(settlementID)
	if s == nil {
		return errNotSettlement
	}
	if s.To != caller {
		return errNotPayee
	}
	if s.Status != StatusPending {
		return errNotPending
	}
	if t.Closed {
		return errTabClosed
	}

	now := time.Now()
	s.Status = StatusConfirmed
	s.ResolvedAt = now
	memberOf(t, s.From).Net += s.Amount
	memberOf(t, s.To).Net -= s.Amount
	appendEntry(t, KindSettlement, s.ID, caller, s.From, s.Amount, s.To.String(), s.Note)

	keeperOf(s.To).Confirmed++
	keeperOf(s.From).VolumeSettled += s.Amount
	return nil
}

// CancelSettlement lets either side drop a settlement that never happened.
func CancelSettlement(cur realm, settlementID int) error {
	caller := unsafe.PreviousRealm().Address()
	_, s := findSettlement(settlementID)
	if s == nil {
		return errNotSettlement
	}
	if s.From != caller && s.To != caller {
		return errors.New("only the payer or the receiver can cancel this")
	}
	if s.Status != StatusPending {
		return errNotPending
	}
	s.Status = StatusCanceled
	s.ResolvedAt = time.Now()
	return nil
}

// SettlePlan returns the transfers that bring every member to zero. It pairs
// the largest debtor with the largest creditor each round, which produces at
// most n-1 transfers instead of the n*(n-1)/2 a pairwise list would need.
func SettlePlan(t *Tab) []Transfer {
	debtors := make([]netSide, 0, len(t.Members))
	creditors := make([]netSide, 0, len(t.Members))
	for _, m := range t.Members {
		if m.Net < 0 {
			debtors = append(debtors, netSide{m.Addr, -m.Net})
		} else if m.Net > 0 {
			creditors = append(creditors, netSide{m.Addr, m.Net})
		}
	}

	transfers := make([]Transfer, 0, len(t.Members))
	for len(debtors) > 0 && len(creditors) > 0 {
		sortSide(debtors)
		sortSide(creditors)
		pay := debtors[0].amt
		if creditors[0].amt < pay {
			pay = creditors[0].amt
		}
		transfers = append(transfers, Transfer{From: debtors[0].addr, To: creditors[0].addr, Amount: pay})
		debtors[0].amt -= pay
		creditors[0].amt -= pay
		if debtors[0].amt == 0 {
			debtors = debtors[1:]
		}
		if creditors[0].amt == 0 {
			creditors = creditors[1:]
		}
	}
	return transfers
}

// netSide is one side of the settle-up plan: how much an address owes or is
// owed, as a positive magnitude.
type netSide struct {
	addr address
	amt  int64
}

// sortSide orders by amount descending, then by address, so the plan is
// deterministic for the same state.
func sortSide(s []netSide) {
	for i := 1; i < len(s); i++ {
		for j := i; j > 0; j-- {
			a, b := s[j-1], s[j]
			if b.amt > a.amt || (b.amt == a.amt && b.addr.String() < a.addr.String()) {
				s[j-1], s[j] = b, a
				continue
			}
			break
		}
	}
}
