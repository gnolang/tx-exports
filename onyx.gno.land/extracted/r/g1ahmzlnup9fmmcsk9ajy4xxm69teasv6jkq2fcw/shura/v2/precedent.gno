package shura

// precedent is how a room ruled before under the same rule: earlier decided
// cases, newest first, so members can judge consistently and anyone can see
// whether a room applies its rules the same way to everyone.
func (r *Room) precedent(c *Case, max int) (list []*Case, hidden, shown int) {
	if c.Rule == 0 {
		return
	}
	for i := len(r.cases) - 1; i >= 0; i-- {
		o := mustCase(r.cases[i])
		if o.ID >= c.ID || o.Rule != c.Rule || o.Status == StatusOpen {
			continue
		}
		if o.Status.hides() {
			hidden++
		} else {
			shown++
		}
		if len(list) < max {
			list = append(list, o)
		}
	}
	return
}
