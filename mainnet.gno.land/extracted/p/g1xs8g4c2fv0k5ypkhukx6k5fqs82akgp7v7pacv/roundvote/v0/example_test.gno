package roundvote

func ExampleRound() {
	// Three choices, open from time 0 until time 100.
	r := MustNew(3, 0, 100)
	_ = r.Vote(address("g1v9kxjcm9qqqqqqqqqqqqqqqqqqqqqqqqhkkcn4"), 2, 10)
	_ = r.Vote(address("g1vfhkyqqqqqqqqqqqqqqqqqqqqqqqqqqq99j5a8"), 2, 20)
	_ = r.Vote(address("g1vdshymmvqqqqqqqqqqqqqqqqqqqqqqqqlxn47h"), 0, 30)

	// After the deadline, close it. With one leader the pick is 0.
	if err := r.Close(100, 0); err != nil {
		panic(err)
	}
	println(r.Winner(), r.Total())
	// Output:
	// 2 3
}
