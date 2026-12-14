package settle

import (
	"strconv"
	"testing"
)

func TestGroups(t *testing.T) {
	gs, err := Groups([]Balance{{ID: "z"}, {ID: "x", Amount: 3}, {ID: "y", Amount: -3}, {ID: "a", Amount: 1}, {ID: "b", Amount: -1}})
	if err != nil {
		t.Fatal(err)
	}
	if len(gs) != 2 || len(gs[0]) != 2 || gs[0][0].ID != "a" || gs[0][1].ID != "b" || gs[1][0].ID != "x" {
		t.Fatalf("got %v", gs)
	}
	if gs, _ := Groups(nil); len(gs) != 0 {
		t.Fatalf("empty: %v", gs)
	}
	if _, err := Groups([]Balance{{ID: "a", Amount: 1}}); err != ErrUnbalanced {
		t.Fatalf("unbalanced: %v", err)
	}
	// Above ExactLimit: one group of every non-zero participant.
	bs := []Balance{}
	for i := 0; i < ExactLimit+1; i++ {
		v := int64(1)
		if i%2 == 1 {
			v = -1
		}
		bs = append(bs, Balance{ID: "p" + strconv.Itoa(i), Amount: v})
	}
	bs = append(bs, Balance{ID: "q", Amount: -1}, Balance{ID: "zero"})
	if gs, _ := Groups(bs); len(gs) != 1 || len(gs[0]) != ExactLimit+2 {
		t.Fatalf("fallback: %d groups", len(gs))
	}
}

// Minimal uses exactly n - len(Groups) transfers.
func TestGroupsMatchMinimal(t *testing.T) {
	seed := uint64(7)
	for round := 0; round < 40; round++ {
		bs := []Balance{}
		var sum int64
		for i := 0; i < 8; i++ {
			seed = seed*6364136223846793005 + 1442695040888963407
			v := int64((seed>>33)%9) - 4
			sum += v
			bs = append(bs, Balance{ID: "p" + strconv.Itoa(i), Amount: v})
		}
		bs = append(bs, Balance{ID: "z", Amount: -sum})
		gs, err := Groups(bs)
		if err != nil {
			t.Fatal(err)
		}
		m, _ := Minimal(bs)
		n := 0
		for _, g := range gs {
			var s int64
			for _, b := range g {
				s += b.Amount
				n++
			}
			if s != 0 {
				t.Fatalf("group %v does not sum to zero", g)
			}
		}
		if n != nonZero(bs) || len(m) != n-len(gs) {
			t.Fatalf("%v: %d members, %d groups, %d transfers", bs, n, len(gs), len(m))
		}
	}
}

func TestRoundPlan(t *testing.T) {
	seed := uint64(3)
	for _, unit := range []int64{1, 7, 100, 1_000_000} {
		for round := 0; round < 20; round++ {
			ts := []Transfer{}
			for i := 0; i < 6; i++ {
				seed = seed*6364136223846793005 + 1442695040888963407
				a := int64((seed >> 33) % 5_000_000)
				if a > 0 {
					ts = append(ts, Transfer{From: "p" + strconv.Itoa(i%4), To: "p" + strconv.Itoa(4+i%3), Amount: a})
				}
			}
			plan, dust, err := RoundPlan(ts, unit)
			if err != nil {
				t.Fatal(err)
			}
			bs, _ := FromDebts(ts)
			// The plan plus the dust settles exactly.
			rest := map[string]int64{}
			for _, d := range dust {
				if d.Amount == 0 || d.Amount >= unit || d.Amount <= -unit {
					t.Fatalf("unit %d: dust %v out of range", unit, d)
				}
				rest[d.ID] = d.Amount
			}
			for i := range bs {
				bs[i].Amount -= rest[bs[i].ID]
			}
			checkSettles(t, bs, plan)
			for _, p := range plan {
				if p.Amount%unit != 0 {
					t.Fatalf("unit %d: %v not a multiple", unit, p)
				}
			}
			if unit == 1 && len(dust) != 0 {
				t.Fatalf("unit 1 left dust %v", dust)
			}
		}
	}
	if _, _, err := RoundPlan(nil, 0); err != ErrBadUnit {
		t.Fatalf("unit 0: %v", err)
	}
	if _, _, err := RoundPlan([]Transfer{{From: "a", To: "b", Amount: maxInt64}}, 4); err != ErrOverflow {
		t.Fatalf("round up past maxInt64: %v", err)
	}
	// Everything is dust when every balance is under one unit.
	plan, dust, err := RoundPlan([]Transfer{{From: "a", To: "b", Amount: 40}}, 100)
	if err != nil || len(plan) != 0 || len(dust) != 2 {
		t.Fatalf("small: %v %v %v", plan, dust, err)
	}
}

func TestFromDebts(t *testing.T) {
	bs, err := FromDebts([]Transfer{{From: "b", To: "a", Amount: 5}, {From: "a", To: "a", Amount: 9}, {From: "c", To: "b", Amount: 0}})
	if err != nil {
		t.Fatal(err)
	}
	want := []Balance{{ID: "a", Amount: 5}, {ID: "b", Amount: -5}, {ID: "c"}}
	if len(bs) != len(want) {
		t.Fatalf("got %v", bs)
	}
	for i := range want {
		if bs[i] != want[i] {
			t.Fatalf("got %v, want %v", bs, want)
		}
	}
	bad := []struct {
		ts   []Transfer
		want error
	}{
		{[]Transfer{{From: "", To: "a", Amount: 1}}, ErrEmptyID},
		{[]Transfer{{From: "a", To: "b", Amount: -1}}, ErrNegative},
		{[]Transfer{{From: "a", To: "b", Amount: maxInt64}, {From: "c", To: "b", Amount: 1}}, ErrOverflow},
	}
	for _, c := range bad {
		if _, err := FromDebts(c.ts); err != c.want {
			t.Errorf("%v: got %v, want %v", c.ts, err, c.want)
		}
	}
}

func TestSplitPercent(t *testing.T) {
	cases := []struct {
		total int64
		bps   []int64
		want  []int64
	}{
		{100, []int64{3334, 3333, 3333}, []int64{34, 33, 33}},
		{1, []int64{5000, 5000}, []int64{1, 0}},
		{10, []int64{10000, 0}, []int64{10, 0}},
		{7, []int64{0, 2500, 7500}, []int64{0, 2, 5}},
		{MaxPercentTotal, []int64{1, 9999}, []int64{92233720369, 922244969965108}},
	}
	for _, c := range cases {
		got, err := SplitPercent(c.total, c.bps)
		if err != nil {
			t.Fatalf("%v: %v", c, err)
		}
		for i := range c.want {
			if got[i] != c.want[i] {
				t.Fatalf("SplitPercent(%d, %v) = %v, want %v", c.total, c.bps, got, c.want)
			}
		}
	}
	bad := []struct {
		total int64
		bps   []int64
		want  error
	}{
		{1, nil, ErrNoParts},
		{-1, []int64{10000}, ErrNegative},
		{MaxPercentTotal + 1, []int64{10000}, ErrOverflow},
		{1, []int64{5000, 4999}, ErrBadPercent},
		{1, []int64{10001, -1}, ErrBadPercent},
	}
	for _, c := range bad {
		if _, err := SplitPercent(c.total, c.bps); err != c.want {
			t.Errorf("%v: got %v, want %v", c, err, c.want)
		}
	}
}
