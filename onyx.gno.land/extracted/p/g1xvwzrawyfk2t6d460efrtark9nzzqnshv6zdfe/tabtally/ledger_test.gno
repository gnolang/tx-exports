package tabtally

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func addrs(names ...string) []address {
	out := make([]address, len(names))
	for i, n := range names {
		out[i] = testutils.TestAddress(n)
	}
	return out
}

func TestNewValidation(t *testing.T) {
	a := addrs("alice", "bob", "carol")
	_, err := New(a[:1])
	uassert.ErrorIs(t, err, ErrTooFewMembers)
	_, err = New([]address{a[0], a[0]})
	uassert.ErrorIs(t, err, ErrDuplicateMember)
	many := make([]address, MaxMembers+1)
	for i := range many {
		many[i] = testutils.TestAddress("m" + string(rune('a'+i)))
	}
	_, err = New(many)
	uassert.ErrorIs(t, err, ErrTooManyMembers)
	l, err := New(a)
	urequire.NoError(t, err)
	uassert.Equal(t, 3, len(l.Members()))
	uassert.True(t, l.IsSettled())
}

func TestSplitExact(t *testing.T) {
	parts, err := Split(100, []int64{1, 1, 1})
	urequire.NoError(t, err)
	uassert.Equal(t, int64(34), parts[0]) // earliest gets the spare unit
	uassert.Equal(t, int64(33), parts[1])
	uassert.Equal(t, int64(33), parts[2])

	parts, err = Split(10, []int64{3, 1})
	urequire.NoError(t, err)
	uassert.Equal(t, int64(8), parts[0]) // 7.5 -> 8, 2.5 -> 2
	uassert.Equal(t, int64(2), parts[1])

	_, err = Split(0, []int64{1})
	uassert.ErrorIs(t, err, ErrBadAmount)
	_, err = Split(5, []int64{1, 0})
	uassert.ErrorIs(t, err, ErrBadWeights)
	_, err = Split(5, nil)
	uassert.ErrorIs(t, err, ErrNoParticipants)
}

func TestSplitNeverLeavesDust(t *testing.T) {
	for amount := int64(1); amount <= 200; amount++ {
		for n := 1; n <= 7; n++ {
			w := make([]int64, n)
			for i := range w {
				w[i] = int64(i%3 + 1)
			}
			parts, err := Split(amount, w)
			urequire.NoError(t, err)
			var sum int64
			for _, p := range parts {
				sum += p
			}
			if sum != amount {
				t.Fatalf("amount %d n %d: parts sum to %d", amount, n, sum)
			}
		}
	}
}

func TestExpenseAndPlan(t *testing.T) {
	a := addrs("alice", "bob", "carol")
	alice, bob, carol := a[0], a[1], a[2]
	l, _ := New(a)

	// Alice pays 90 for everyone, Bob pays 30 for himself and Carol.
	_, err := l.AddExpense(alice, 90, a, nil)
	urequire.NoError(t, err)
	_, err = l.AddExpense(bob, 30, []address{bob, carol}, nil)
	urequire.NoError(t, err)
	urequire.NoError(t, l.Check())

	uassert.Equal(t, int64(60), l.Net(alice))  // +90 -30
	uassert.Equal(t, int64(-15), l.Net(bob))   // +30 -30 -15
	uassert.Equal(t, int64(-45), l.Net(carol)) // -30 -15

	plan := l.Plan()
	uassert.Equal(t, 2, len(plan))
	uassert.Equal(t, carol, plan[0].From)
	uassert.Equal(t, alice, plan[0].To)
	uassert.Equal(t, int64(45), plan[0].Amount)
	uassert.Equal(t, bob, plan[1].From)
	uassert.Equal(t, int64(15), plan[1].Amount)

	for _, tr := range plan {
		urequire.NoError(t, l.AddPayment(tr.From, tr.To, tr.Amount))
	}
	uassert.True(t, l.IsSettled())
	uassert.Equal(t, 0, len(l.Plan()))
}

func TestWeightedExpense(t *testing.T) {
	a := addrs("alice", "bob")
	l, _ := New(a)
	shares, err := l.AddExpense(a[0], 100, a, []int64{1, 3})
	urequire.NoError(t, err)
	uassert.Equal(t, int64(25), shares[0].Amount)
	uassert.Equal(t, int64(75), shares[1].Amount)
	uassert.Equal(t, int64(-75), l.Net(a[1]))
}

func TestExpenseValidation(t *testing.T) {
	a := addrs("alice", "bob")
	stranger := testutils.TestAddress("mallory")
	l, _ := New(a)
	_, err := l.AddExpense(a[0], 0, a, nil)
	uassert.ErrorIs(t, err, ErrBadAmount)
	_, err = l.AddExpense(stranger, 10, a, nil)
	uassert.ErrorIs(t, err, ErrNotMember)
	_, err = l.AddExpense(a[0], 10, []address{stranger}, nil)
	uassert.ErrorIs(t, err, ErrNotMember)
	_, err = l.AddExpense(a[0], 10, nil, nil)
	uassert.ErrorIs(t, err, ErrNoParticipants)
	_, err = l.AddExpense(a[0], 10, []address{a[1], a[1]}, nil)
	uassert.ErrorIs(t, err, ErrDuplicateMember)
	_, err = l.AddExpense(a[0], 10, a, []int64{1})
	uassert.ErrorIs(t, err, ErrBadWeights)
	// nothing above may have changed the books
	uassert.True(t, l.IsSettled())
}

func TestPaymentRules(t *testing.T) {
	a := addrs("alice", "bob", "carol")
	l, _ := New(a)
	_, _ = l.AddExpense(a[0], 90, a, nil) // bob and carol owe alice 30 each

	uassert.ErrorIs(t, l.AddPayment(a[1], a[1], 5), ErrSelfPayment)
	uassert.ErrorIs(t, l.AddPayment(a[1], a[2], 5), ErrNotCreditor) // carol is not owed
	uassert.ErrorIs(t, l.AddPayment(a[0], a[1], 5), ErrNotDebtor)   // alice owes nothing
	uassert.ErrorIs(t, l.AddPayment(a[1], a[0], 31), ErrOverpay)
	uassert.ErrorIs(t, l.AddPayment(a[1], a[0], 0), ErrBadAmount)
	urequire.NoError(t, l.AddPayment(a[1], a[0], 30))
	uassert.Equal(t, int64(0), l.Net(a[1]))
	uassert.Equal(t, int64(30), l.Net(a[0]))
	urequire.NoError(t, l.Check())
}

func TestRevert(t *testing.T) {
	a := addrs("alice", "bob", "carol")
	l, _ := New(a)
	shares, _ := l.AddExpense(a[0], 100, a, nil)
	l.Revert(a[0], 100, shares)
	uassert.True(t, l.IsSettled())
}

// A deterministic pseudo-random torture test: whatever happens, the books
// balance, the plan settles everyone, and it never needs more than n-1 transfers.
func TestPlanAlwaysSettles(t *testing.T) {
	seed := int64(12345)
	next := func(n int64) int64 {
		seed = (seed*1103515245 + 12345) % 2147483648
		return seed % n
	}
	for round := 0; round < 40; round++ {
		n := int(next(7)) + 2
		names := make([]string, n)
		for i := range names {
			names[i] = "p" + string(rune('a'+i))
		}
		a := addrs(names...)
		l, err := New(a)
		urequire.NoError(t, err)
		for e := 0; e < 12; e++ {
			payer := a[next(int64(n))]
			var parts []address
			var weights []int64
			for _, m := range a {
				if next(2) == 0 {
					parts = append(parts, m)
					weights = append(weights, next(4)+1)
				}
			}
			if len(parts) == 0 {
				parts = []address{payer}
				weights = []int64{1}
			}
			_, err := l.AddExpense(payer, next(10000)+1, parts, weights)
			urequire.NoError(t, err)
			urequire.NoError(t, l.Check())
		}
		plan := l.Plan()
		if len(plan) > n-1 {
			t.Fatalf("round %d: %d transfers for %d members", round, len(plan), n)
		}
		for _, tr := range plan {
			urequire.NoError(t, l.AddPayment(tr.From, tr.To, tr.Amount))
		}
		if !l.IsSettled() {
			t.Fatalf("round %d: not settled after following the plan", round)
		}
	}
}
