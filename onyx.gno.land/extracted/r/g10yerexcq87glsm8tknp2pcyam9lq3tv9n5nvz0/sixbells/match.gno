package sixbells

const bells = 6
const empty = "000000"

// Staff numbers start at one. Zero means that a bell is uncovered.
type schedule struct {
	staff [bells]int
	total int
	need  string
}

func valid(s string) bool {
	if len(s) != bells {
		return false
	}
	for i := 0; i < bells; i++ {
		if s[i] != '0' && s[i] != '1' {
			return false
		}
	}
	return true
}

// Try to fit one more person, moving incumbents only if all stay assigned.
// Earlier signups keep priority. The ascending UTC scan breaks other ties.
func place(masks []string, person int, staff *[bells]int, seen *[bells]bool) bool {
	for i := 0; i < bells; i++ {
		if masks[person-1][i] == '0' || seen[i] {
			continue
		}
		seen[i] = true
		if staff[i] == 0 || place(masks, staff[i], staff, seen) {
			staff[i] = person
			return true
		}
	}
	return false
}

func solve(masks []string) schedule {
	var out schedule
	for i := 0; i < len(masks) && out.total < bells; i++ {
		var seen [bells]bool
		if place(masks, i+1, &out.staff, &seen) {
			out.total++
		}
	}

	// Traverse alternating paths backwards from every uncovered bell.
	// A new volunteer helps iff they offer a reached bell. Every neighbor of
	// this set is matched inside it, so its deficit certifies optimality.
	var queue [bells]int
	need := []byte(empty)
	n := 0
	for i := 0; i < bells; i++ {
		if out.staff[i] == 0 {
			need[i] = '1'
			queue[n] = i
			n++
		}
	}
	for head := 0; head < n; head++ {
		for i := 0; i < bells; i++ {
			p := out.staff[i]
			if need[i] == '0' && masks[p-1][queue[head]] == '1' {
				need[i] = '1'
				queue[n] = i
				n++
			}
		}
	}
	out.need = string(need)
	return out
}
