package rubricbench

// THROWAWAY gas-measurement helpers. Never part of the real realm.

import (
	"chain"
	"strconv"

	jury "gno.land/p/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/jurybench"
)

const benchSalt = "bench-salt-0123456789"

// FillDummies adds n fake raters with 1 GNOT of book-entry stake.
func FillDummies(cur realm, from, n int) int {
	owner.AssertOwnedBy(cur.Previous().Address())
	for i := from; i < from+n; i++ {
		a := chain.PackageAddress("gno.land/r/dummy/d" + strconv.Itoa(i))
		must(court.Join(a, 1_000_000, jury.CommitHash(1, benchSalt+strconv.Itoa(i), a)))
		raters.Set(a.String(), &rater{name: "dummy" + strconv.Itoa(i)})
	}
	return court.JurorCount()
}

// VoteAll commits and reveals vote 1 for every seat of the current round.
func VoteAll(cur realm, id uint64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	c, _ := court.Case(id)
	r, _ := court.Round(id, c.Rounds-1)
	for _, s := range r.Seats {
		must(court.Commit(id, s.Juror, jury.CommitHash(1, benchSalt, s.Juror)))
	}
	for _, s := range r.Seats {
		must(court.Reveal(id, s.Juror, 1, benchSalt))
	}
}

// AppealFree opens an appeal without payment.
func AppealFree(cur realm, id uint64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	fee, err := court.AppealFee(id)
	must(err)
	must(court.Appeal(id, owner.Owner(), fee))
}

// RenderCost renders a page inside a transaction to measure its gas.
func RenderCost(cur realm, path string) int { return len(Render(path)) }
