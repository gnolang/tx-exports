package dice

func ExampleRoll() {
	seed := Seed("my-game", "round:1")
	r, err := Roll(seed, "2d6+1")
	if err != nil {
		panic(err)
	}
	println(r.Total >= 3 && r.Total <= 13)
	println(r.Spec.String())
	// Output:
	// true
	// 2d6+1
}
