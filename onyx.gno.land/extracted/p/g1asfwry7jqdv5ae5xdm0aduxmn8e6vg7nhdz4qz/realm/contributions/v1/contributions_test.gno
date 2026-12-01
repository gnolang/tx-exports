package contributions

import "testing"

func TestRecordsAndTotals(t *testing.T) {
	contributor := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	digest := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	record, ok := New("realm", "review", contributor, digest, 100)
	if !ok || record.Contributor != contributor {
		t.Fatal("expected valid contribution evidence")
	}
	if _, ok := New("realm", "review", contributor, "bad-hash", 100); ok {
		t.Fatal("bad evidence digest should be rejected")
	}
	totals, ok := (Totals{}).Add(15)
	if !ok || totals.Accepted != 1 || totals.Paid != 15 {
		t.Fatal("expected confirmed payout to be recorded")
	}
	if _, ok := totals.Add(-1); ok {
		t.Fatal("negative payouts must fail")
	}
}
