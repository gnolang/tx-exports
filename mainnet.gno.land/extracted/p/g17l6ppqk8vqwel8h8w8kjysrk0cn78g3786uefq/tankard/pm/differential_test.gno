package pm

import (
	"testing"
	"time"
)

// TestPayoutMatchesReference checks the integer payout against the formula it
// is supposed to implement, computed in floating point.
//
// The realm never uses floats: money is int64 ugnot. The fee is truncated down
// and each winner's share is truncated down, so the integer payout can sit up
// to two ugnot away from the exact answer in either direction (truncating the
// fee hands a fraction of a ugnot to the winners, truncating the share takes a
// fraction back). This test pins that gap: for a grid of pools and stakes the
// integer result stays within two ugnot of the exact value, never pays less
// than the stake, and the whole winning side never takes more than the pot
// minus the fee. If a future change starts rounding in the winners' favour
// without bound, or drops the fee, this fails.
func TestPayoutMatchesReference(t *testing.T) {
	pools := []int64{1000, 2500, 9999, 100000, 1234567, 33333333}
	losing := []int64{1000, 2000, 9999, 100000, 777777, 12345678}
	feeRate := float64(FeeBps) / float64(Bps)

	cases := 0
	for _, win := range pools {
		for _, lose := range losing {
			m := &Market{
				ID:             1,
				Question:       "does the integer math match the formula?",
				Outcomes:       []Outcome{{Name: "Yes"}, {Name: "No"}},
				CloseTime:      time.Unix(1700000000, 0).UTC(),
				CreatedAt:      time.Unix(1699990000, 0).UTC(),
				MinBet:         1000,
				Status:         Open,
				WinningOutcome: -1,
			}
			m.Outcomes[0].Pool = win
			m.Outcomes[1].Pool = lose
			m.Resolve(0, "the reference says yes")

			stakes := []int64{1, win / 3, win / 2, win - 1, win}
			for _, stake := range stakes {
				if stake <= 0 {
					continue
				}
				got := m.Payout(stake)
				want := float64(stake) + (float64(lose)*(1-feeRate))*float64(stake)/float64(win)
				diff := float64(got) - want
				if diff < 0 {
					diff = -diff
				}
				if diff >= 2 {
					t.Fatalf("pool %d/%d stake %d: paid %d, %.4f away from the exact %.4f (more than truncation allows)",
						win, lose, stake, got, diff, want)
				}
				if got < stake {
					t.Fatalf("pool %d/%d stake %d: paid %d, less than the stake", win, lose, stake, got)
				}
				if got > stake+lose {
					t.Fatalf("pool %d/%d stake %d: paid %d, more than stake plus the losing pool", win, lose, stake, got)
				}
				cases++
			}

			// The whole winning side cannot take more than the pot less the fee.
			paidAll := m.Payout(win)
			pot := win + lose
			fee := lose * FeeBps / Bps
			if paidAll > pot-fee {
				t.Fatalf("pool %d/%d: the only winner would take %d of a %d pot with a %d fee", win, lose, paidAll, pot, fee)
			}
		}
	}
	if cases < 100 {
		t.Fatalf("only %d payout cases ran", cases)
	}

	// Many small winners: truncation happens per claim, so 97 winners each lose
	// a fraction of a ugnot. The sum still must not exceed the pot minus the fee,
	// and the leftover must stay under one ugnot per winner.
	win, lose := int64(97000), int64(50000)
	m := &Market{
		ID:             2,
		Question:       "many small winners",
		Outcomes:       []Outcome{{Name: "Yes"}, {Name: "No"}},
		CloseTime:      time.Unix(1700000000, 0).UTC(),
		CreatedAt:      time.Unix(1699990000, 0).UTC(),
		MinBet:         1000,
		Status:         Open,
		WinningOutcome: -1,
	}
	m.Outcomes[0].Pool = win
	m.Outcomes[1].Pool = lose
	m.Resolve(0, "yes")
	var paid int64
	const winners = 97
	for i := 0; i < winners; i++ {
		paid += m.Payout(win / winners)
	}
	fee := lose * FeeBps / Bps
	if paid > win+lose-fee {
		t.Fatalf("%d winners took %d of a %d pot with a %d fee", winners, paid, win+lose, fee)
	}
	if win+lose-fee-paid >= winners {
		t.Fatalf("%d winners left %d ugnot on the table, more than one per claim", winners, win+lose-fee-paid)
	}
	t.Logf("%d payout cases matched the float reference within two ugnot", cases)
}
