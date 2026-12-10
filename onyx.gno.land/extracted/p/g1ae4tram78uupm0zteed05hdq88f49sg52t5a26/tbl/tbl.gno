package tbl

// State is passed BY VALUE to rules. Note: Points (map) and Members (slice) are references.
type State struct {
	Members []string
	Points  map[string]int
	Pot     int
	Turn    int
}

// Delta is what a rule wants to change. Mint>0 mints points, Mint<0 burns; 0 = conservative.
type Delta struct {
	Points map[string]int
	Pot    int
	Mint   int
	Note   string
}

type Rule interface {
	Name() string
	Apply(s State) (Delta, error)
}

// Total = sum of member points + pot
func (s State) Total() int {
	t := s.Pot
	for _, m := range s.Members {
		t += s.Points[m]
	}
	return t
}

// Sum = net change in total (points deltas + pot delta)
func (d Delta) Sum() int {
	t := d.Pot
	for _, v := range d.Points {
		t += v
	}
	return t
}
