package panon

func Probe() int {
	s := []struct {
		n int
		x string
	}{
		{1, "a"},
		{2, "b"},
	}
	return s[0].n + s[1].n
}
