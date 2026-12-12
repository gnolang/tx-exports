package assurance

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	t0    = time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	dl    = t0.Add(24 * time.Hour)
	after = dl.Add(time.Second)
	ada   = testutils.TestAddress("ada")
	bayo  = testutils.TestAddress("bayo")
	chi   = testutils.TestAddress("chi")
)

func mustNew(t *testing.T, goal, bonus int64) *Pool {
	p, err := New(goal, bonus, dl, t0)
	uassert.NoError(t, err)
	return p
}

func TestNewValidation(t *testing.T) {
	_, err := New(0, 1, dl, t0)
	uassert.ErrorIs(t, err, ErrInvalidGoal)
	_, err = New(100, 0, dl, t0)
	uassert.ErrorIs(t, err, ErrInvalidBonus)
	_, err = New(100, 101, dl, t0)
	uassert.ErrorIs(t, err, ErrInvalidBonus)
	_, err = New(100, 5, t0, t0)
	uassert.ErrorIs(t, err, ErrInvalidDeadline)
}

func TestFundsAtGoal(t *testing.T) {
	p := mustNew(t, 100, 10)
	uassert.NoError(t, p.Pledge(ada, 60, t0))
	uassert.Equal(t, Open.String(), p.State(t0).String())
	uassert.ErrorIs(t, p.Pledge(bayo, 41, t0), ErrOverGoal)
	uassert.NoError(t, p.Pledge(bayo, 40, t0))
	uassert.Equal(t, Funded.String(), p.State(t0).String())
	uassert.Equal(t, Funded.String(), p.State(after).String()) // stays funded after deadline
	uassert.ErrorIs(t, p.Pledge(chi, 1, t0), ErrNotOpen)
	uassert.Equal(t, int64(10), p.OrganiserBonusOwed(t0))
	_, err := p.RefundOwed(ada, after)
	uassert.ErrorIs(t, err, ErrNotFailed)
}

func TestFailureRefundsWithBonusAndZeroDust(t *testing.T) {
	p := mustNew(t, 1000, 100)
	uassert.NoError(t, p.Pledge(ada, 100, t0))
	uassert.NoError(t, p.Pledge(bayo, 200, t0))
	uassert.NoError(t, p.Pledge(chi, 33, t0))
	uassert.Equal(t, Failed.String(), p.State(after).String())

	var sum int64
	for _, w := range []address{ada, bayo, chi} {
		owed, err := p.RefundOwed(w, after)
		uassert.NoError(t, err)
		sum += owed
		p.MarkRefunded(w)
		_, err = p.RefundOwed(w, after)
		uassert.ErrorIs(t, err, ErrAlreadyClaimed)
	}
	// 100*100/333=30, 100*200/333=60, 100*33/333=9 -> 99 bonus paid, 1 dust
	uassert.Equal(t, int64(333+99), sum)
	uassert.Equal(t, int64(1), p.OrganiserBonusOwed(after))
	uassert.Equal(t, int64(333+100), sum+p.OrganiserBonusOwed(after))
}

func TestUnpledge(t *testing.T) {
	p := mustNew(t, 100, 10)
	uassert.NoError(t, p.Pledge(ada, 30, t0))
	uassert.NoError(t, p.Pledge(ada, 20, t0))
	amt, err := p.Unpledge(ada, t0)
	uassert.NoError(t, err)
	uassert.Equal(t, int64(50), amt)
	uassert.Equal(t, int64(0), p.Total())
	_, err = p.Unpledge(ada, t0)
	uassert.ErrorIs(t, err, ErrNoPledge)
	uassert.NoError(t, p.Pledge(bayo, 10, t0))
	_, err = p.Unpledge(bayo, after)
	uassert.ErrorIs(t, err, ErrNotOpen)
}

func TestNoPledgersFailure(t *testing.T) {
	p := mustNew(t, 100, 10)
	uassert.Equal(t, int64(10), p.OrganiserBonusOwed(after))
}

func TestMulDivLarge(t *testing.T) {
	// 9e12 * 9e12 overflows int64 but not the 128-bit path.
	uassert.Equal(t, int64(9_000_000_000_000), MulDiv(9_000_000_000_000, 9_000_000_000_000, 9_000_000_000_000))
	uassert.Equal(t, int64(3), MulDiv(10, 1, 3))
}
