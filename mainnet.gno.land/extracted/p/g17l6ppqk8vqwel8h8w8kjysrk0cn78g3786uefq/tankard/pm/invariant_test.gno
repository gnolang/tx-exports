package pm

import (
	"testing"
	"time"
)

func newTestMarket(cur realm, t *testing.T, id uint64, stakes []int64) *Market {
	t.Helper()
	now := time.Now()
	names := make([]string, len(stakes))
	for i := range stakes {
		names[i] = string(rune('A' + i))
	}
	m, err := NewMarket(id, "Will the invariant hold?", names, "test", "test", now.Add(time.Hour), now, 1000)
	if err != nil {
		t.Fatal(err)
	}
	for i, s := range stakes {
		m.Stake(i, s)
	}
	return m
}

// TestPayoutConservation is the money-safety invariant: whatever the stakes and
// whichever outcome wins, the payouts the realm promises plus the fee it keeps
// never exceed the pot. If this breaks, the last claimants cannot be paid.
func TestPayoutConservation(cur realm, t *testing.T) {
	amounts := []int64{1000, 1001, 999999, 1000000, 1000001, 3000000, 12345678}
	for _, a := range amounts {
		for _, b := range amounts {
			for _, c := range amounts {
				stakes := []int64{a, b, c}
				pot := a + b + c
				for win := 0; win < 3; win++ {
					m := newTestMarket(cur, t, 1, stakes)
					m.Resolve(win, "A wins")
					fee, distributable := m.FeeAndDistributable()
					if fee < 0 || distributable < 0 {
						t.Fatalf("negative fee or distributable: %d %d", fee, distributable)
					}
					// One holder of the whole winning side.
					paid := m.Payout(m.Outcomes[win].Pool)
					if paid+fee > pot {
						t.Fatalf("stakes %v win %d: paid %d + fee %d > pot %d", stakes, win, paid, fee, pot)
					}
					if dust := pot - paid - fee; dust != 0 {
						t.Fatalf("stakes %v win %d: single winner left %d ugnot unaccounted", stakes, win, dust)
					}
					// The winning side split across three holders: rounding down
					// can leave at most one ugnot per holder behind.
					winPool := m.Outcomes[win].Pool
					parts := []int64{winPool / 3, winPool / 3, winPool - 2*(winPool/3)}
					var split int64
					for _, p := range parts {
						if p > 0 {
							split += m.Payout(p)
						}
					}
					if split+fee > pot {
						t.Fatalf("stakes %v win %d: split paid %d + fee %d > pot %d", stakes, win, split, fee, pot)
					}
					if dust := pot - split - fee; dust < 0 || dust > 3 {
						t.Fatalf("stakes %v win %d: split dust %d", stakes, win, dust)
					}
				}
			}
		}
	}
}

// TestFeeNeverEatsThePot guards the fee: it is 2% of the losing pool, never
// more than that pool, and a winning stake always comes back whole.
func TestFeeNeverEatsThePot(cur realm, t *testing.T) {
	m := newTestMarket(cur, t, 2, []int64{1000000, 1})
	m.Resolve(0, "A wins")
	fee, distributable := m.FeeAndDistributable()
	if fee+distributable != 1 {
		t.Fatalf("fee %d + distributable %d should equal the 1 ugnot losing pool", fee, distributable)
	}
	if got := m.Payout(1000000); got != 1000000+distributable {
		t.Fatalf("winner got %d, want stake back plus the losing pool", got)
	}
}
