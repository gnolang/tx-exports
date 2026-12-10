package automation

import "testing"

func TestExecutionGuard(t *testing.T) {
	keeper := address("g1pjgrt39grq2qf7nflwr7eht5d7kwa64x66pctv")
	p := &policy{keeper: keeper, amount: 10, max: 10, total: 20, expires: 1000, next: 80, vault: 20, nonce: 2}
	if reason := authorizeExecution(p, keeper, 2, 80); reason != "" {
		t.Fatal(reason)
	}
	if authorizeExecution(p, address("g14fqsevre6yjkq5frpkf00zs34rdq82huv6ykxv"), 2, 80) != "keeper not authorized" ||
		authorizeExecution(p, keeper, 1, 80) != "invalid execution nonce" ||
		authorizeExecution(p, keeper, 2, 79) != "payment not due" ||
		authorizeExecution(p, keeper, 2, 1000) != "policy inactive" {
		t.Fatal("execution guard accepted an unauthorized payment")
	}
	p.paused = true
	if authorizeExecution(p, keeper, 2, 80) != "policy inactive" {
		t.Fatal("paused policy was accepted")
	}
	p.paused = false
	p.spent = 11
	if authorizeExecution(p, keeper, 2, 80) != "spending limit or vault balance exceeded" {
		t.Fatal("over-budget payment was accepted")
	}
}
