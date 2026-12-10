package automation_sdk

import "testing"

func TestBudget(t *testing.T) {
	if !Validate(10, 15, 20, 60, 1, 100) || Validate(16, 15, 20, 60, 1, 100) ||
		Validate(10, 15, 20, 59, 1, 100) || Validate(10, 15, 20, 60, 100, 100) {
		t.Fatal("unexpected policy validation")
	}
	if !CanPay(10, 15, 20, 10, 10) || CanPay(10, 15, 20, 11, 10) || CanPay(10, 15, 20, 10, 9) {
		t.Fatal("unexpected spending decision")
	}
}
