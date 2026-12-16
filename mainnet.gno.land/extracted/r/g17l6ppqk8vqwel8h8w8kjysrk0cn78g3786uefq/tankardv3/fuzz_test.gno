package tankardv3

import (
	"testing"

	"gno.land/p/g17l6ppqk8vqwel8h8w8kjysrk0cn78g3786uefq/tankard/pm"
)

// lcg is a tiny deterministic generator. The fuzz here must be reproducible:
// a failure has to be replayable from the seed printed in the message, which a
// time-seeded generator would not give us.
type lcg uint64

func (l *lcg) next() uint64 {
	*l = lcg(uint64(*l)*6364136223846793005 + 1442695040888963407)
	return uint64(*l) >> 33
}

type fuzzTotals struct {
	u    address
	win  int64
	lose int64
}

type fuzzPosition struct {
	u    address
	side int
	amt  int64
}

func (l *lcg) between(lo, hi int64) int64 {
	if hi <= lo {
		return lo
	}
	return lo + int64(l.next()%uint64(hi-lo))
}

// TestClaimAccountingFuzz hammers the money paths with randomised stakes,
// sides and winners, and balances the books after every round. The invariants
// are the ones a user actually cares about:
//
//  1. a winner is never paid less than the stake they put in;
//  2. the realm never pays out more than the pot it took in;
//  3. what the realm keeps is exactly the house half of the fee plus rounding
//     dust, so nothing leaks and nothing is minted;
//  4. a loser's claim is refused without moving a coin, and a second claim on
//     the same position aborts instead of paying, so a payout cannot be drawn
//     twice;
//  5. the market's own total pool equals what was staked.
//
// It runs 60 rounds across both outcomes, with stakes from the 1000 ugnot
// minimum up to millions, so the multiplier ranges from about x1.02 to x1000.
func TestClaimAccountingFuzz(cur realm, t *testing.T) {
	r := lcg(20261218) // the day judging starts, so the seed is easy to remember
	bettors := []address{alice, bob, carol, dave}

	for round := 0; round < 60; round++ {
		start := bal(realmAddr)
		mid := openMarket(cur, t, 600)

		// At least one bet on each side, so the market has a real price and a
		// winning side that holds money. Extra bets are random.
		positions := []fuzzPosition{
			{bettors[r.between(0, 4)], 0, r.between(1000, 3000000)},
			{bettors[r.between(0, 4)], 1, r.between(1000, 3000000)},
		}
		extra := int(r.between(0, 3))
		for i := 0; i < extra; i++ {
			positions = append(positions, fuzzPosition{
				bettors[r.between(0, 4)],
				int(r.between(0, 2)),
				r.between(1000, 3000000),
			})
		}
		var staked int64
		for _, p := range positions {
			betAs(cur, p.u, mid, p.side, p.amt)
			staked += p.amt
		}
		m := GetMarket(mid)
		if m.TotalPool() != staked {
			t.Fatalf("round %d: pool %d, staked %d", round, m.TotalPool(), staked)
		}

		// Alternate which side wins so both payout branches are exercised.
		winner := int(r.between(0, 2))
		testing.SkipHeights(800)
		propose(cur, bettors[3], mid, winner, ProposeBond)
		testing.SkipHeights(700)
		testing.SetRealm(testing.NewUserRealm(bettors[1]))
		Finalize(cross(cur), mid)

		m = GetMarket(mid)
		var sideSum int64
		for _, p := range positions {
			if p.side == winner {
				sideSum += p.amt
			}
		}
		if m.Outcomes[winner].Pool != sideSum {
			t.Fatalf("round %d: winning pool %d, our stakes on it %d (mid %d, positions %v)",
				round, m.Outcomes[winner].Pool, sideSum, mid, positions)
		}
		if m.Status != pm.Resolved || m.WinningOutcome != winner {
			t.Fatalf("round %d: status %v winner %d, wanted %d", round, m.Status, m.WinningOutcome, winner)
		}

		// Claim once per address: Claim settles everything that address holds in
		// the market, so a second call is the "already claimed" abort, not a
		// second payout. Sum each address's stake by side first.
		totals := make([]fuzzTotals, 4)
		for i := range totals {
			totals[i] = fuzzTotals{u: bettors[i]}
		}
		for _, p := range positions {
			for i := range totals {
				if totals[i].u == p.u {
					if p.side == winner {
						totals[i].win += p.amt
					} else {
						totals[i].lose += p.amt
					}
				}
			}
		}

		var paid int64
		winners := 0
		for i := 0; i < len(totals); i++ {
			u := totals[i].u
			win := totals[i].win
			lose := totals[i].lose
			if win == 0 && lose == 0 {
				continue // never bet in this market
			}
			if win == 0 {
				// A pure loser has nothing to claim: the realm must refuse, and
				// must not move a coin for the attempt. SetRealm has to happen
				// outside the recovered closure: inside it, the realm is not
				// switched and the call would run as the previous bettor.
				before := bal(u)
				testing.SetRealm(testing.NewUserRealm(u))
				var got int64
				if r := revive(func() {
					got = Claim(cross(cur), mid)
				}); r == nil {
					t.Fatalf("round %d: loser %s was allowed to claim %d", round, u, got)
				}
				if bal(u) != before {
					t.Fatalf("round %d: loser %s balance moved on a refused claim", round, u)
				}
				continue
			}
			winners++
			testing.SetRealm(testing.NewUserRealm(u))
			before := bal(u)
			got := Claim(cross(cur), mid)
			if bal(u) != before+got {
				t.Fatalf("round %d: payout for %s did not land", round, u)
			}
			if got < win {
				t.Fatalf("round %d: winner %s paid %d, below stake %d", round, u, got, win)
			}
			paid += got
			// A second claim on the same market must abort rather than pay twice.
			testing.SetRealm(testing.NewUserRealm(u))
			if r := revive(func() {
				Claim(cross(cur), mid)
			}); r == nil {
				t.Fatalf("round %d: %s drew a second payout", round, u)
			}
		}

		pot := m.TotalPool()
		fee := m.FeeCollected
		dust := pot - paid - fee
		if dust < 0 {
			t.Fatalf("round %d: paid %d plus fee %d exceeds pot %d", round, paid, fee, pot)
		}
		if dust >= int64(winners) {
			t.Fatalf("round %d: rounding dust %d too large for %d winners", round, dust, winners)
		}
		house := fee - fee/4 - fee/4
		if got, want := bal(realmAddr), start+house+dust; got != want {
			t.Fatalf("round %d: realm holds %d, want %d (house %d, dust %d, seed 20261218)",
				round, got, want, house, dust)
		}
	}
}
