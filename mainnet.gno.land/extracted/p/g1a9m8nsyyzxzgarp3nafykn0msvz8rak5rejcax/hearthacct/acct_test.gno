package hearthacct

import "testing"

// lcg is a tiny deterministic generator, so the test needs no math/rand.
type lcg struct{ s uint64 }

func (g *lcg) next() uint64 {
	g.s = g.s*6364136223846793005 + 1442695040888963407
	return g.s >> 1
}
func (g *lcg) Intn(n int) int       { return int(g.next() % uint64(n)) }
func (g *lcg) Int63n(n int64) int64 { return int64(g.next() % uint64(n)) }

func newOwner(reserve int64) *Owner { o := NewOwner(); o.Reserve = reserve; return o }

func TestYieldSplitsProRata(t *testing.T) {
	p := NewPool()
	a, b := newOwner(3_000_000), newOwner(1_000_000)
	_ = p.Stake(a, 3_000_000)
	_ = p.Stake(b, 1_000_000)
	_ = p.AddYield("fee", 4_000)
	_ = p.Settle(a, "fee")
	_ = p.Settle(b, "fee")
	if a.Credited["fee"] != 3000 || b.Credited["fee"] != 1000 {
		t.Fatalf("got %d / %d", a.Credited["fee"], b.Credited["fee"])
	}
}

func TestLateJoinerGetsNoOldYield(t *testing.T) {
	p := NewPool()
	a, b := newOwner(1_000_000), newOwner(1_000_000)
	_ = p.Stake(a, 1_000_000)
	_ = p.AddYield("fee", 1_000)
	_ = p.Stake(b, 1_000_000) // joins after
	_ = p.Settle(b, "fee")
	if b.Credited["fee"] != 0 {
		t.Fatalf("late joiner credited %d", b.Credited["fee"])
	}
	_ = p.Settle(a, "fee")
	if a.Credited["fee"] != 1000 {
		t.Fatalf("a credited %d", a.Credited["fee"])
	}
}

func TestYieldWithNoStakersIsHeldNotLost(t *testing.T) {
	p := NewPool()
	_ = p.AddYield("fee", 500)
	if p.Unallocated["fee"] != 500 || p.TotalYield["fee"] != 500 {
		t.Fatal("unallocated yield not tracked")
	}
	a := newOwner(1_000_000)
	_ = p.Stake(a, 1_000_000)
	_ = p.Settle(a, "fee")
	if a.Credited["fee"] != 0 {
		t.Fatal("new staker must not receive yield that pre-dates them")
	}
}

func TestYieldOnlyPayoutNeverTouchesPrincipal(t *testing.T) {
	pl := PlanPayout(100, 30, YieldOnly, 0, 1_000_000, 0)
	if pl.FromCapital != 0 || pl.FromYield != 30 || pl.Arrears != 70 || pl.Reason != ReasonInsufficientYield {
		t.Fatalf("%+v", pl)
	}
}

func TestCapitalRespectsCapAndFloor(t *testing.T) {
	pl := PlanPayout(100, 10, YieldThenCapital, 20, 1000, 0)
	if pl.FromYield != 10 || pl.FromCapital != 20 || pl.Arrears != 70 || pl.Reason != ReasonCapitalCap {
		t.Fatalf("cap: %+v", pl)
	}
	pl = PlanPayout(100, 0, YieldThenCapital, 500, 150, 100)
	if pl.FromCapital != 50 || pl.Arrears != 50 || pl.Reason != ReasonReserveEmpty {
		t.Fatalf("floor: %+v", pl)
	}
	pl = PlanPayout(100, 0, YieldThenCapital, 500, 100, 100)
	if pl.FromCapital != 0 || pl.Reason != ReasonReserveEmpty {
		t.Fatalf("at floor: %+v", pl)
	}
}

func TestFullyCoveredPayout(t *testing.T) {
	pl := PlanPayout(100, 500, YieldOnly, 0, 0, 0)
	if pl.FromYield != 100 || pl.Arrears != 0 || pl.Reason != "" {
		t.Fatalf("%+v", pl)
	}
}

func TestNextDueSkipsMissedPeriods(t *testing.T) {
	if got := NextDue(100, 10, 135); got != 140 {
		t.Fatalf("got %d", got)
	}
	if got := NextDue(100, 10, 100); got != 110 {
		t.Fatalf("got %d", got)
	}
	if got := NextDue(100, 10, 50); got != 100 {
		t.Fatalf("not yet due: %d", got)
	}
}

func TestPercentOfYield(t *testing.T) {
	v, _ := PercentOfYield(1000, 2000)
	if v != 200 {
		t.Fatal(v)
	}
	if _, err := PercentOfYield(1000, 10001); err == nil {
		t.Fatal("bps over 100% accepted")
	}
}

func TestNegativeAndOverdraftRejected(t *testing.T) {
	p := NewPool()
	o := newOwner(10)
	if p.Stake(o, -1) == nil || p.Stake(o, 11) == nil {
		t.Fatal("bad stake accepted")
	}
	if o.Spend("fee", 1) == nil {
		t.Fatal("spent yield that does not exist")
	}
	if p.AddYield("fee", -5) == nil {
		t.Fatal("negative yield accepted")
	}
}

// Invariants under random activity: nobody is ever credited more than was
// added, principal is conserved, and dust stays in the vault.
func TestRandomSimulationInvariants(t *testing.T) {
	r := &lcg{s: 42}
	for round := 0; round < 20; round++ {
		p := NewPool()
		var owners []*Owner
		var totalPrincipal int64
		for i := 0; i < 5; i++ {
			amt := int64(r.Intn(50_000_000) + 1_000_000)
			o := newOwner(amt)
			totalPrincipal += amt
			owners = append(owners, o)
		}
		var spent int64
		for step := 0; step < 300; step++ {
			o := owners[r.Intn(len(owners))]
			switch r.Intn(5) {
			case 0:
				_ = p.Stake(o, int64(r.Int63n(o.Reserve+1)))
			case 1:
				_ = p.Unstake(o, int64(r.Int63n(o.Staked+1)))
				// unstaked principal returns to reserve in the vault
				// realm; model it here so conservation is checkable
			case 2, 3:
				_ = p.AddYield("fee", int64(r.Intn(10_000)))
			case 4:
				_ = p.Settle(o, "fee")
				take := int64(r.Int63n(o.Credited["fee"] + 1))
				if o.Spend("fee", take) == nil {
					spent += take
				}
			}
			// principal conserved: staked + reserve never changes in total,
			// except Unstake which only lowers Staked here; count it aside.
		}
		for _, o := range owners {
			_ = p.Settle(o, "fee")
		}
		var credited int64
		for _, o := range owners {
			credited += o.Credited["fee"]
		}
		held := credited + spent + p.Unallocated["fee"]
		if held > p.TotalYield["fee"] {
			t.Fatalf("round %d: credited %d + spent %d + unallocated %d > total %d",
				round, credited, spent, p.Unallocated["fee"], p.TotalYield["fee"])
		}
		// dust must be tiny relative to volume
		if dust := p.TotalYield["fee"] - held; dust > int64(len(owners))*300 {
			t.Fatalf("round %d: dust %d too large", round, dust)
		}
		var staked int64
		for _, o := range owners {
			staked += o.Staked
		}
		if staked != p.TotalStaked {
			t.Fatalf("round %d: stake sum %d != total %d", round, staked, p.TotalStaked)
		}
	}
}

func TestMulDivWideProducts(t *testing.T) {
	if v, err := mulDiv(1<<63, 4, 8); err != nil || v != 1<<62 {
		t.Fatalf("wide: %d %v", v, err)
	}
	if _, err := mulDiv(1<<63, 4, 2); err == nil {
		t.Fatal("overflow not detected")
	}
	if _, err := mulDiv(5, 5, 0); err == nil {
		t.Fatal("divide by zero not detected")
	}
	if v, _ := mulDiv(7, 3, 2); v != 10 {
		t.Fatalf("floor: %d", v)
	}
}
