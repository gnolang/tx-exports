package taverntab

import (
	"testing"
)

// A tiny deterministic PRNG so the property tests explore thousands
// of cases and still fail identically on every machine.
type rng struct{ state int64 }

func (r *rng) next(n int64) int64 {
	r.state = (r.state*6364136223846793005 + 1442695040888963407) & 0x7fffffffffffffff
	return (r.state >> 16) % n
}

func TestApportionExactCases(t *testing.T) {
	cases := []struct {
		amount  int64
		weights []int64
		want    []int64
	}{
		{100, []int64{1, 1, 1}, []int64{34, 33, 33}}, // the classic
		{1, []int64{1, 1, 1}, []int64{1, 0, 0}},      // one ugnot, three people
		{2, []int64{1, 1, 1}, []int64{1, 1, 0}},      //
		{10, []int64{1, 2, 1}, []int64{3, 5, 2}},     // remainders .5/0/.5 -> earlier member wins
		{1000000, []int64{1, 1, 1, 1}, []int64{250000, 250000, 250000, 250000}},
		{7, []int64{3, 3, 1}, []int64{3, 3, 1}},          //
		{5, []int64{1, 1}, []int64{3, 2}},                //
		{MaxAmountUgnot, []int64{1000, 1000, 1000}, nil}, // cap × max weight: no overflow
		{999999999999999, []int64{1000, 1, 7, 999}, nil}, //
		{42, []int64{1}, []int64{42}},                    // solo share
	}
	for ci, c := range cases {
		got := apportion(c.amount, c.weights)
		var sum int64
		for _, v := range got {
			sum += v
			if v < 0 {
				t.Fatalf("case %d: negative share %d", ci, v)
			}
		}
		if sum != c.amount {
			t.Fatalf("case %d: shares sum to %d, amount is %d", ci, sum, c.amount)
		}
		if c.want != nil {
			for i := range c.want {
				if got[i] != c.want[i] {
					t.Fatalf("case %d share %d: got %d want %d (all: %v)", ci, i, got[i], c.want[i], got)
				}
			}
		}
	}
}

// The promise, checked 2,000 times: shares always sum to the exact
// amount, and every share is the floor or the ceiling of the exact
// fractional share — nobody is ever off by more than one ugnot.
func TestApportionProperty(t *testing.T) {
	r := &rng{state: 20261212}
	for iter := 0; iter < 2000; iter++ {
		n := int(r.next(32)) + 1
		weights := make([]int64, n)
		var total int64
		for i := range weights {
			weights[i] = r.next(1000) + 1
			total += weights[i]
		}
		amount := r.next(1000000000000) + 1
		got := apportion(amount, weights)
		var sum int64
		for i, v := range got {
			sum += v
			floor := amount * weights[i] / total
			if v != floor && v != floor+1 {
				t.Fatalf("iter %d: share %d is %d, exact floor %d", iter, i, v, floor)
			}
		}
		if sum != amount {
			t.Fatalf("iter %d: sum %d != amount %d", iter, sum, amount)
		}
		// Determinism: same input, same output, every node.
		again := apportion(amount, weights)
		for i := range got {
			if got[i] != again[i] {
				t.Fatalf("iter %d: non-deterministic apportionment", iter)
			}
		}
	}
}

func TestPlanExactCases(t *testing.T) {
	if p := planTransfers([]int64{0, 0, 0}); len(p) != 0 {
		t.Fatalf("settled tab needs no payments, got %v", p)
	}
	// Exact match pays directly, even with a bigger creditor around.
	p := planTransfers([]int64{-500, 500, -900, 900})
	if len(p) != 2 {
		t.Fatalf("two exact pairs should be two payments, got %v", p)
	}
	// One creditor, many debtors: everyone pays her, n-1 payments.
	p = planTransfers([]int64{1000, -100, -200, -300, -400})
	if len(p) != 4 {
		t.Fatalf("expected 4 payments, got %v", p)
	}
	for _, tr := range p {
		if tr.to != 0 {
			t.Fatalf("all payments should go to the only creditor: %v", p)
		}
	}
	// A circle of debts nets to nothing before the plan even starts;
	// a near-circle settles in one.
	p = planTransfers([]int64{-1, 0, 1})
	if len(p) != 1 || p[0].amount != 1 {
		t.Fatalf("one ugnot, one payment: %v", p)
	}
}

// The plan's contract, checked 2,000 times on random ledgers:
// positive payments, debtor→creditor only, at most n−1 of them,
// and applying them zeroes every balance exactly.
func TestPlanProperty(t *testing.T) {
	r := &rng{state: 987654321}
	for iter := 0; iter < 2000; iter++ {
		n := int(r.next(31)) + 2
		nets := make([]int64, n)
		// Random expenses: someone fronts, everyone shares.
		for e := 0; e < int(r.next(40))+1; e++ {
			payer := int(r.next(int64(n)))
			amount := r.next(500000000) + 1
			weights := make([]int64, n)
			for i := range weights {
				weights[i] = r.next(4) + 1
			}
			shares := apportion(amount, weights)
			nets[payer] += amount
			for i := range nets {
				nets[i] -= shares[i]
			}
		}
		nonZero := 0
		for _, v := range nets {
			if v != 0 {
				nonZero++
			}
		}
		plan := planTransfers(nets)
		if nonZero > 0 && len(plan) > nonZero-1 {
			t.Fatalf("iter %d: %d payments for %d non-zero members (bound is %d)",
				iter, len(plan), nonZero, nonZero-1)
		}
		work := make([]int64, n)
		copy(work, nets)
		for _, tr := range plan {
			if tr.amount <= 0 {
				t.Fatalf("iter %d: non-positive payment %v", iter, tr)
			}
			if nets[tr.from] >= 0 || nets[tr.to] <= 0 {
				t.Fatalf("iter %d: payment not debtor→creditor: %v nets %v", iter, tr, nets)
			}
			work[tr.from] += tr.amount
			work[tr.to] -= tr.amount
		}
		for i, v := range work {
			if v != 0 {
				t.Fatalf("iter %d: member %d left at %d ugnot", iter, i, v)
			}
		}
	}
}

func TestValidAddress(t *testing.T) {
	good := []string{
		"g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65m", // the deployer
		"g1j7xv0t5futu02xqyq759cnefqnkqtvc6frldfh",
		"g1l09sz47shz5v4pfn2g0j7nnu7z49vf05577525",
	}
	for _, a := range good {
		if !validAddress(a) {
			t.Fatalf("rejected a real address: %s", a)
		}
	}
	bad := []string{
		"g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65n",  // last char mistyped
		"g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65",   // truncated
		"g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65mm", // too long
		"cosmos1tesxqd46zlnjmx0tucxeav9qmcpjycp2ms", // wrong chain
		"g15tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65M",  // uppercase
		"g11tesxqd46zlnjmx0tucxeav9qmcpjycp2ms65m",  // '1' is not in the bech32 charset payload here
		"", "g1", "not an address",
	}
	for _, a := range bad {
		if validAddress(a) {
			t.Fatalf("accepted a bad address: %q", a)
		}
	}
	// Every single-character typo of a real address must bounce.
	// (Bech32 guarantees this; we check our implementation earns it.)
	const charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
	real := good[0]
	checked := 0
	for i := 2; i < len(real); i++ {
		for j := 0; j < len(charset); j++ {
			if charset[j] == real[i] {
				continue
			}
			typo := real[:i] + string(charset[j]) + real[i+1:]
			if validAddress(typo) {
				t.Fatalf("typo accepted at position %d: %s", i, typo)
			}
			checked++
		}
	}
	if checked != 38*31 {
		t.Fatalf("expected to check %d typos, checked %d", 38*31, checked)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := map[int64]string{
		0: "0", 1: "0.000001", -1: "-0.000001", 1000000: "1",
		12345678: "12.345678", 5000000: "5", -2500000: "-2.5",
		100000: "0.1", 999999: "0.999999", 1000000000000000: "1000000000",
	}
	for in, want := range cases {
		if got := formatGNOT(in); got != want {
			t.Fatalf("formatGNOT(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestMdEscape(t *testing.T) {
	evil := "x | [claim](https://evil.example) <script> # hi"
	got := mdEscape(evil)
	for _, raw := range []string{" | ", "[claim]", "<script>"} {
		if contains(got, raw) {
			t.Fatalf("mdEscape left %q live in %q", raw, got)
		}
	}
	if mdEscape("Dinner — nasi padang 🍚") != "Dinner — nasi padang 🍚" {
		t.Fatalf("mdEscape mangled ordinary text: %q", mdEscape("Dinner — nasi padang 🍚"))
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}
