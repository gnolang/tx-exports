package cosmos

import "strings"

var (
	onsets = []string{"k", "v", "th", "s", "r", "m", "l", "d", "n", "z", "b", "t", "ph", "qu", "dr", "st", "c", "g", "y", "x"}
	vowels = []string{"a", "e", "i", "o", "u", "ae", "ei", "ia", "ou", "y"}
	codas  = []string{"", "", "", "n", "r", "s", "l", "th", "x", "m"}
)

// starName gives every system a pronounceable, deterministic name.
func starName(x, y int64) string {
	r := newRng(cellHash(x, y, saltName))
	n := r.between(2, 3)
	// Plain + concatenation: far cheaper in Gno gas than strings.Builder.
	s := ""
	for i := int64(0); i < n; i++ {
		s += onsets[r.intn(uint64(len(onsets)))]
		s += vowels[r.intn(uint64(len(vowels)))]
		if i == n-1 || r.percent(30) {
			s += codas[r.intn(uint64(len(codas)))]
		}
	}
	return strings.ToUpper(s[:1]) + s[1:]
}
