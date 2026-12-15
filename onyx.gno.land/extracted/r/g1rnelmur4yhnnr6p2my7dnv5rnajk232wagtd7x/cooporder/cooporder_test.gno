package cooporder

import "testing"

// Addresses are plain strings cast to address in tests; the pure logic
// layer never touches the chain, so these run under `gno test` without
// a banker or origin-send setup.

func reset() {
	orders = nil
	nextID = 1
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic", name)
		}
	}()
	fn()
}

func TestFullFlow(t *testing.T) {
	reset()
	org := address("g1organiser")
	sup := address("g1supplier")
	id := createOrder(org, sup, "Bale seed order", "120 bags certified wheat seed", 1000000, 30, 1000)
	o := mustOrder(id)
	contribute(o, address("g1a"), 400000, 10)
	contribute(o, address("g1b"), 350000, 11)
	if o.state != StateOpen {
		t.Fatalf("state before target = %s", o.state)
	}
	contribute(o, address("g1c"), 250000, 12)
	if o.state != StateFunded {
		t.Fatalf("state at target = %s", o.state)
	}
	dep := releaseDeposit(o, org)
	if dep.to != sup || dep.amount != 300000 {
		t.Fatalf("deposit = %+v", dep)
	}
	if _, done := confirmDelivery(o, address("g1a")); done {
		t.Fatal("one of three votes must not release")
	}
	p, done := confirmDelivery(o, address("g1b"))
	if !done || p.amount != 700000 || p.to != sup {
		t.Fatalf("quorum payout = %+v done=%v", p, done)
	}
	if o.state != StateDelivered || o.released != o.target {
		t.Fatalf("final state %s released %d", o.state, o.released)
	}
}

func TestGuards(t *testing.T) {
	reset()
	org := address("g1organiser")
	sup := address("g1supplier")
	id := createOrder(org, sup, "Feed order", "dairy feed", 500000, 20, 100)
	o := mustOrder(id)
	mustPanic(t, "overpay", func() { contribute(o, address("g1a"), 500001, 1) })
	mustPanic(t, "late contribute", func() { contribute(o, address("g1a"), 1, 101) })
	mustPanic(t, "deposit before funded", func() { releaseDeposit(o, org) })
	contribute(o, address("g1a"), 500000, 2)
	mustPanic(t, "deposit by stranger", func() { releaseDeposit(o, address("g1x")) })
	releaseDeposit(o, org)
	mustPanic(t, "double deposit", func() { releaseDeposit(o, org) })
	mustPanic(t, "vote by non payer", func() { confirmDelivery(o, address("g1x")) })
	confirmDelivery(o, address("g1a"))
	if o.state != StateDelivered {
		t.Fatalf("single member quorum state = %s", o.state)
	}
}

func TestRefundAfterExpiry(t *testing.T) {
	reset()
	id := createOrder(address("g1org"), address("g1sup"), "Fertiliser", "DAP 50kg bags", 900000, 40, 50)
	o := mustOrder(id)
	contribute(o, address("g1a"), 300000, 10)
	mustPanic(t, "refund before deadline", func() { refund(o, address("g1a"), 50) })
	p := refund(o, address("g1a"), 51)
	if p.amount != 300000 || o.state != StateExpired {
		t.Fatalf("refund = %+v state %s", p, o.state)
	}
	mustPanic(t, "double refund", func() { refund(o, address("g1a"), 52) })
	mustPanic(t, "refund non payer", func() { refund(o, address("g1z"), 52) })
}

func TestCreateValidation(t *testing.T) {
	reset()
	mustPanic(t, "supplier is organiser", func() {
		createOrder(address("g1a"), address("g1a"), "x", "y", 1, 10, 10)
	})
	mustPanic(t, "bad percent", func() {
		createOrder(address("g1a"), address("g1b"), "x", "y", 1, 95, 10)
	})
	mustPanic(t, "markdown title", func() {
		createOrder(address("g1a"), address("g1b"), "# hi", "y", 1, 10, 10)
	})
}
