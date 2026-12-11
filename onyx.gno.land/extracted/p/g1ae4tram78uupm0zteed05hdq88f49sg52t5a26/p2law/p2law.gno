package p2law

// (a) p/ top-level func: panics when x == 0
func Top(x int) int { return 100 / x }

// (b) p/ value-type method
type V struct{ D int }

func (v V) Apply(x int) int { return x / v.D }
