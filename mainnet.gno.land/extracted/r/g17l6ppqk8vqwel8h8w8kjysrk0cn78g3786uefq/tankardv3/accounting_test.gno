package tankardv3

import (
	"testing"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// TestCoinsAreConserved follows one market from open to the last claim and
// balances the realm's books at the end: it never pays out more than it took
// in, every winner gets at least their stake back, and what the realm keeps is
// exactly the house share of the fee plus rounding dust.
func TestCoinsAreConserved(cur realm, t *testing.T) {
	start := bal(realmAddr)
	mid := openMarket(cur, t, 600)

	winners := []struct {
		u address
		a int64
	}{{alice, 3000001}, {bob, 1111111}, {carol, 499999}}
	losers := []struct {
		u address
		a int64
	}{{dave, 2000003}, {creator, 700001}}

	var staked int64
	for _, w := range winners {
		betAs(cur, w.u, mid, 0, w.a)
		staked += w.a
	}
	for _, l := range losers {
		betAs(cur, l.u, mid, 1, l.a)
		staked += l.a
	}

	testing.SkipHeights(800)
	propose(cur, dave, mid, 0, ProposeBond)
	testing.SkipHeights(700)
	testing.SetRealm(testing.NewUserRealm(bob))
	Finalize(cross(cur), mid)

	m := GetMarket(mid)
	if m.Status != pm.Resolved || m.WinningOutcome != 0 {
		t.Fatalf("market not resolved to outcome 0: status %v winner %d", m.Status, m.WinningOutcome)
	}
	if m.TotalPool() != staked {
		t.Fatalf("pool %d, staked %d", m.TotalPool(), staked)
	}

	var paid int64
	for _, w := range winners {
		testing.SetRealm(testing.NewUserRealm(w.u))
		before := bal(w.u)
		got := Claim(cross(cur), mid)
		if bal(w.u) != before+got {
			t.Fatalf("payout for %s did not land", w.u)
		}
		if got < w.a {
			t.Fatalf("winner %s paid %d, below stake %d", w.u, got, w.a)
		}
		paid += got
	}

	pot := m.TotalPool()
	fee := m.FeeCollected
	dust := pot - paid - fee
	if dust < 0 {
		t.Fatalf("paid %d plus fee %d exceeds pot %d", paid, fee, pot)
	}
	if dust >= int64(len(winners)) {
		t.Fatalf("rounding dust %d too large for %d winners", dust, len(winners))
	}
	house := fee - fee/4 - fee/4
	if got, want := bal(realmAddr), start+house+dust; got != want {
		t.Fatalf("realm holds %d, want %d (house %d, dust %d)", got, want, house, dust)
	}
}

// TestTinyWinningPoolStillPaysWhole pushes the payout math to its edge: two
// minimum bets beat one large one, so the multiplier is in the hundreds. The
// realm must still pay both winners their full share without spending a coin
// of other people's money.
func TestTinyWinningPoolStillPaysWhole(cur realm, t *testing.T) {
	start := bal(realmAddr)
	mid := openMarket(cur, t, 600)

	betAs(cur, alice, mid, 0, 1000)
	betAs(cur, bob, mid, 0, 1000)
	betAs(cur, carol, mid, 1, 3000000)

	testing.SkipHeights(800)
	propose(cur, dave, mid, 0, ProposeBond)
	testing.SkipHeights(700)
	testing.SetRealm(testing.NewUserRealm(dave))
	Finalize(cross(cur), mid)

	m := GetMarket(mid)
	if m.Status != pm.Resolved || m.WinningOutcome != 0 {
		t.Fatalf("market not resolved to outcome 0: status %v winner %d", m.Status, m.WinningOutcome)
	}
	if got := m.Payout(1000); got < 900*1000 {
		t.Fatalf("multiplier too small: a 1000 ugnot stake pays %d", got)
	}

	var paid int64
	for _, w := range []address{alice, bob} {
		testing.SetRealm(testing.NewUserRealm(w))
		paid += Claim(cross(cur), mid)
	}

	pot := m.TotalPool()
	fee := m.FeeCollected
	if paid+fee > pot {
		t.Fatalf("paid %d plus fee %d exceeds pot %d", paid, fee, pot)
	}
	dust := pot - paid - fee
	house := fee - fee/4 - fee/4
	if got, want := bal(realmAddr), start+house+dust; got != want {
		t.Fatalf("realm holds %d, want %d (house %d, dust %d)", got, want, house, dust)
	}
}
