package settle

// The package-doc example: a +8, e +9, b -2, c -7, d -8.
func ExampleMinimal() {
	ts, err := Minimal([]Balance{
		{ID: "a", Amount: 8},
		{ID: "e", Amount: 9},
		{ID: "b", Amount: -2},
		{ID: "c", Amount: -7},
		{ID: "d", Amount: -8},
	})
	if err != nil {
		panic(err)
	}
	for _, t := range ts {
		println(t.String())
	}
	// Output:
	// d -> a: 8
	// c -> e: 7
	// b -> e: 2
}

// Greedy on the same balances needs one transfer more.
func ExampleGreedy() {
	ts, err := Greedy([]Balance{
		{ID: "a", Amount: 8},
		{ID: "e", Amount: 9},
		{ID: "b", Amount: -2},
		{ID: "c", Amount: -7},
		{ID: "d", Amount: -8},
	})
	if err != nil {
		panic(err)
	}
	for _, t := range ts {
		println(t.String())
	}
	// Output:
	// d -> e: 8
	// c -> a: 7
	// b -> a: 1
	// b -> e: 1
}

// Record who owes whom and let the Ledger net it out.
func ExampleLedger() {
	l := NewLedger()
	l.Owe("bob", "alice", 10)   // bob owes alice 10
	l.Owe("carol", "alice", 20) // carol owes alice 20
	l.Paid("bob", "alice", 4)   // bob paid 4 back
	ts, err := l.Transfers()
	if err != nil {
		panic(err)
	}
	for _, t := range ts {
		println(t.String())
	}
	// Output:
	// carol -> alice: 20
	// bob -> alice: 6
}

func ExampleSplitEqual() {
	parts, _ := SplitEqual(10, 3)
	println(parts[0], parts[1], parts[2])
	// Output:
	// 4 3 3
}

func ExampleSplitWeighted() {
	parts, _ := SplitWeighted(100, []int64{2, 1, 1})
	println(parts[0], parts[1], parts[2])
	parts, _ = SplitWeighted(10, []int64{1, 1, 1})
	println(parts[0], parts[1], parts[2])
	parts, _ = SplitWeighted(7, []int64{3, 1})
	println(parts[0], parts[1])
	// Output:
	// 50 25 25
	// 4 3 3
	// 5 2
}

// The a..e balances form two independent groups: Minimal settles each alone.
func ExampleGroups() {
	gs, _ := Groups([]Balance{
		{ID: "a", Amount: 8}, {ID: "e", Amount: 9},
		{ID: "b", Amount: -2}, {ID: "c", Amount: -7}, {ID: "d", Amount: -8},
	})
	for _, g := range gs {
		line := g[0].ID
		for _, b := range g[1:] {
			line += " " + b.ID
		}
		println(line)
	}
	// Output:
	// a d
	// b c e
}

// Pay in round hundreds; the small change is reported as dust.
func ExampleRoundPlan() {
	plan, dust, _ := RoundPlan([]Transfer{
		{From: "c", To: "a", Amount: 1050},
		{From: "b", To: "a", Amount: 990},
	}, 100)
	for _, t := range plan {
		println(t.String())
	}
	for _, d := range dust {
		println(d.ID, d.Amount)
	}
	// Output:
	// b -> a: 1000
	// c -> a: 1000
	// a 40
	// b 10
	// c -50
}

// Three IOUs in a loop net down to one debt: bob owes carol 6.
func ExampleFromDebts() {
	bs, _ := FromDebts([]Transfer{
		{From: "bob", To: "alice", Amount: 10},
		{From: "alice", To: "carol", Amount: 10},
		{From: "carol", To: "bob", Amount: 4},
	})
	for _, b := range bs {
		println(b.ID, b.Amount)
	}
	// Output:
	// alice 0
	// bob -6
	// carol 6
}

func ExampleSplitPercent() {
	parts, _ := SplitPercent(100, []int64{3334, 3333, 3333})
	println(parts[0], parts[1], parts[2])
	parts, _ = SplitPercent(999, []int64{5000, 2500, 2500})
	println(parts[0], parts[1], parts[2])
	// Output:
	// 34 33 33
	// 499 250 250
}
