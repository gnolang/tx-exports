package hireling

import "testing"

func TestCompiles(t *testing.T) {
	var p Pool
	if p.TotalShares != 0 || FeeOwnerBps+FeeVoucherBps+FeeTreasuryBps != 10_000 {
		t.Fatal("unexpected stub state")
	}
}
