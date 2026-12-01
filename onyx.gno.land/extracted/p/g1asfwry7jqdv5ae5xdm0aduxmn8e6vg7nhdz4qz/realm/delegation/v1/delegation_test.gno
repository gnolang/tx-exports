package delegation

import "testing"

func TestGrantScopeAndAllowance(t *testing.T) {
	actor := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	grant, ok := New(actor, "review-payout", 15, 10, 40)
	if !ok || grant.Allows(actor, "review-payout", 1, 9) ||
		grant.Allows(actor, "review-payout", 1, 40) || grant.Allows(actor, "admin", 1, 15) {
		t.Fatal("expected a bounded grant for one operation")
	}
	spent, ok := grant.Spend(actor, "review-payout", 12, 10)
	if !ok || spent.Remaining() != 3 || grant.Remaining() != 15 {
		t.Fatal("spend should consume allowance only on the returned grant")
	}
	if _, ok := spent.Spend(actor, "review-payout", 4, 12); ok {
		t.Fatal("overspending should fail")
	}
	if spent.Revoke().Allows(actor, "review-payout", 1, 15) {
		t.Fatal("revocation must disable the grant")
	}
}
