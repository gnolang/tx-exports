package hisaab

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	ravi  = testutils.TestAddress("ravi")
	priya = testutils.TestAddress("priya")
	amit  = testutils.TestAddress("amit")
)

func reset() {
	entries = avl.NewTree()
	byAddr = avl.NewTree()
	lastID = 0
}

func mustRecord(t *testing.T, cred, debt address, amt, note string) uint64 {
	t.Helper()
	id, err := record(cred, debt, amt, note)
	urequire.NoError(t, err)
	return id
}

func TestRecordValidation(t *testing.T) {
	reset()
	_, err := record(ravi, ravi, "100", "self")
	uassert.ErrorIs(t, err, ErrSelf)
	_, err = record(ravi, address("g1notanaddress"), "100", "")
	uassert.ErrorIs(t, err, ErrBadAddress)
	_, err = record(ravi, priya, "0", "")
	uassert.ErrorIs(t, err, errBadAmount)
	_, err = record(ravi, priya, "10", strings.Repeat("x", 141))
	uassert.ErrorIs(t, err, ErrNoteTooLong)
	uassert.Equal(t, 0, entries.Size())

	id := mustRecord(t, ravi, priya, "450", "chai | samosa\nfor team")
	uassert.Equal(t, uint64(1), id)
	e, _ := getEntry(id)
	uassert.Equal(t, int64(45000), e.Amount)
	uassert.Equal(t, "chai / samosa for team", e.Note)
	uassert.True(t, e.Status == Pending, "status is "+e.Status.String())
	uassert.Equal(t, 1, len(idsFor(ravi)))
	uassert.Equal(t, 1, len(idsFor(priya)))
	uassert.Equal(t, 0, len(idsFor(amit)))
}

func TestPendingDoesNotCount(t *testing.T) {
	reset()
	mustRecord(t, ravi, priya, "450", "")
	owed, owes := NetOf(ravi)
	uassert.Equal(t, int64(0), owed)
	uassert.Equal(t, int64(0), owes)
}

func TestConfirmRules(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "450", "")
	uassert.ErrorIs(t, confirm(ravi, id), ErrNotDebtor)
	uassert.ErrorIs(t, confirm(amit, id), ErrNotDebtor)
	uassert.ErrorIs(t, confirm(priya, 99), ErrNotFound)
	urequire.NoError(t, confirm(priya, id))
	uassert.ErrorIs(t, confirm(priya, id), ErrNotPending)

	owed, owes := NetOf(ravi)
	uassert.Equal(t, int64(45000), owed)
	uassert.Equal(t, int64(0), owes)
	owed, owes = NetOf(priya)
	uassert.Equal(t, int64(0), owed)
	uassert.Equal(t, int64(45000), owes)
	uassert.Equal(t, int64(45000), PairBalance(ravi, priya))
	uassert.Equal(t, int64(-45000), PairBalance(priya, ravi))
}

func TestDispute(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "450", "")
	uassert.ErrorIs(t, dispute(ravi, id, "nope"), ErrNotDebtor)
	uassert.ErrorIs(t, dispute(priya, id, "  "), ErrReasonMissing)
	urequire.NoError(t, dispute(priya, id, "I paid in cash already"))
	e, _ := getEntry(id)
	uassert.True(t, e.Status == Disputed, "status is "+e.Status.String())
	uassert.Equal(t, "I paid in cash already", e.Reason)
	uassert.ErrorIs(t, confirm(priya, id), ErrNotPending)
	uassert.ErrorIs(t, settle(ravi, id, "10"), ErrNotConfirmed)
	uassert.Equal(t, int64(0), PairBalance(ravi, priya))
	// creditor can withdraw a disputed entry
	urequire.NoError(t, cancel(ravi, id))
	uassert.True(t, e.Status == Cancelled, "status is "+e.Status.String())
}

func TestCreditorSettleIsFinal(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "1,000", "")
	urequire.NoError(t, confirm(priya, id))
	uassert.ErrorIs(t, settle(amit, id, "10"), ErrNotParty)
	uassert.ErrorIs(t, settle(ravi, id, "1000.01"), ErrTooMuch)
	urequire.NoError(t, settle(ravi, id, "400"))
	e, _ := getEntry(id)
	uassert.Equal(t, int64(40000), e.Paid)
	uassert.True(t, e.Status == Confirmed, "status is "+e.Status.String())
	uassert.Equal(t, int64(60000), PairBalance(ravi, priya))
	urequire.NoError(t, settle(ravi, id, "600"))
	uassert.True(t, e.Status == Settled, "status is "+e.Status.String())
	uassert.Equal(t, int64(0), PairBalance(ravi, priya))
	uassert.ErrorIs(t, settle(ravi, id, "1"), ErrClosed)
	uassert.ErrorIs(t, cancel(ravi, id), ErrClosed)
}

func TestDebtorClaimFlow(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "500", "")
	uassert.ErrorIs(t, settle(priya, id, "100"), ErrNotConfirmed)
	urequire.NoError(t, confirm(priya, id))

	urequire.NoError(t, settle(priya, id, "200"))
	e, _ := getEntry(id)
	uassert.Equal(t, int64(20000), e.Claimed)
	uassert.Equal(t, int64(0), e.Paid)
	// a claim does not change the balance until the creditor accepts
	uassert.Equal(t, int64(50000), PairBalance(ravi, priya))
	uassert.ErrorIs(t, settle(priya, id, "50"), ErrClaimOpen)
	uassert.ErrorIs(t, acceptPayment(priya, id), ErrNotCreditor)

	urequire.NoError(t, rejectPayment(ravi, id, "not received on UPI"))
	uassert.Equal(t, int64(0), e.Claimed)
	uassert.ErrorIs(t, acceptPayment(ravi, id), ErrNoClaim)

	urequire.NoError(t, settle(priya, id, "200"))
	urequire.NoError(t, acceptPayment(ravi, id))
	uassert.Equal(t, int64(20000), e.Paid)
	uassert.Equal(t, int64(30000), PairBalance(ravi, priya))

	uassert.ErrorIs(t, settle(priya, id, "300.01"), ErrTooMuch)
	urequire.NoError(t, settle(priya, id, "300"))
	urequire.NoError(t, acceptPayment(ravi, id))
	uassert.True(t, e.Status == Settled, "status is "+e.Status.String())
}

func TestCreditorSettleDropsStaleClaim(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "500", "")
	urequire.NoError(t, confirm(priya, id))
	urequire.NoError(t, settle(priya, id, "400"))
	urequire.NoError(t, settle(ravi, id, "300"))
	e, _ := getEntry(id)
	// 200 left, a 400 claim can no longer be valid
	uassert.Equal(t, int64(0), e.Claimed)
	uassert.Equal(t, int64(30000), e.Paid)
}

func TestWaiveRest(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "500", "")
	urequire.NoError(t, confirm(priya, id))
	urequire.NoError(t, settle(ravi, id, "100"))
	uassert.ErrorIs(t, cancel(priya, id), ErrNotCreditor)
	urequire.NoError(t, cancel(ravi, id))
	uassert.Equal(t, int64(0), PairBalance(ravi, priya))
	uassert.ErrorIs(t, settle(priya, id, "1"), ErrClosed)
}

func TestNettingAcrossPeople(t *testing.T) {
	reset()
	a := mustRecord(t, ravi, priya, "1,000", "dinner")
	b := mustRecord(t, priya, ravi, "300", "cab")
	c := mustRecord(t, amit, ravi, "250.50", "movie")
	d := mustRecord(t, ravi, amit, "99", "pending only")
	urequire.NoError(t, confirm(priya, a))
	urequire.NoError(t, confirm(ravi, b))
	urequire.NoError(t, confirm(ravi, c))
	_ = d

	bal, peers := balanceOf(ravi)
	uassert.Equal(t, int64(100000), bal.OwedToMe)
	uassert.Equal(t, int64(30000+25050), bal.IOwe)
	uassert.Equal(t, int64(100000-55050), bal.Net())
	uassert.Equal(t, int64(70000), peers.Get(priya.String()).(int64))
	uassert.Equal(t, int64(-25050), peers.Get(amit.String()).(int64))
	uassert.Equal(t, int64(70000), PairBalance(ravi, priya))
	uassert.Equal(t, int64(-25050), PairBalance(ravi, amit))
	uassert.Equal(t, int64(0), PairBalance(priya, amit))
	uassert.Equal(t, 4, EntryCount())
}

func TestHistory(t *testing.T) {
	reset()
	id := mustRecord(t, ravi, priya, "500", "")
	urequire.NoError(t, confirm(priya, id))
	urequire.NoError(t, settle(ravi, id, "500"))
	e, _ := getEntry(id)
	uassert.Equal(t, 4, len(e.History))
	uassert.True(t, strings.Contains(e.History[0], "recorded ₹500"))
	uassert.True(t, strings.Contains(e.History[3], "fully settled"))
}
