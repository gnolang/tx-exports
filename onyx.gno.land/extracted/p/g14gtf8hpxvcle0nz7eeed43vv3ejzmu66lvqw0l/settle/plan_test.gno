package settle

import "testing"

func TestNet(t *testing.T) {
	ts, err := Net([]Transfer{
		{From: "a", To: "b", Amount: 10},
		{From: "b", To: "a", Amount: 4},
		{From: "c", To: "a", Amount: 3},
		{From: "c", To: "a", Amount: 2},
		{From: "d", To: "e", Amount: 5},
		{From: "e", To: "d", Amount: 5},
		{From: "f", To: "f", Amount: 9},
	})
	if err != nil {
		t.Fatal(err)
	}
	want := []Transfer{{From: "a", To: "b", Amount: 6}, {From: "c", To: "a", Amount: 5}}
	sameTransfers(t, "net", ts, want)
	if _, err := Net([]Transfer{{From: "a", To: "b", Amount: -1}}); err != ErrNegative {
		t.Fatalf("negative: %v", err)
	}
	if _, err := Net([]Transfer{{From: "", To: "b", Amount: 1}}); err != ErrEmptyID {
		t.Fatalf("empty id: %v", err)
	}
	if _, err := Net([]Transfer{{From: "a", To: "b", Amount: maxInt64}, {From: "a", To: "b", Amount: 1}}); err != ErrOverflow {
		t.Fatalf("overflow: %v", err)
	}
}

// IDs with odd bytes in them must never be merged into one pair.
func TestNetNoKeyCollision(t *testing.T) {
	ts, err := Net([]Transfer{
		{From: "a\x00b", To: "c", Amount: 1},
		{From: "a", To: "b\x00c", Amount: 2},
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(ts) != 2 {
		t.Fatalf("pairs merged: %v", ts)
	}
}

func TestPlanFor(t *testing.T) {
	ts := []Transfer{{"a", "b", 5}, {"c", "a", 2}, {"a", "d", 1}}
	pay, recv := PlanFor(ts, "a")
	if len(pay) != 2 || pay[1].To != "d" || len(recv) != 1 || recv[0].From != "c" {
		t.Fatalf("planfor %v %v", pay, recv)
	}
	if p, r := PlanFor(ts, "z"); len(p) != 0 || len(r) != 0 {
		t.Fatal("unknown id")
	}
}
