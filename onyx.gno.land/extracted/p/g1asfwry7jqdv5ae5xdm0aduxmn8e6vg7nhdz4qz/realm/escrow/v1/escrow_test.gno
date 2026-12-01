package escrow

import "testing"

func TestMilestoneSharesConserveEscrow(t *testing.T) {
	var total int64
	for milestone := 1; milestone <= 8; milestone++ {
		total += Share(2_000_005, 8, milestone)
	}
	if total != 2_000_005 || !ValidTerms(total, 8, 1, 2) {
		t.Fatal("expected positive shares conserving the escrow")
	}
	if ValidTerms(1, 2, 1, 2) || ValidTerms(total, 8, 50, 50) {
		t.Fatal("expected insufficient funding and expired deadlines to fail")
	}
}
