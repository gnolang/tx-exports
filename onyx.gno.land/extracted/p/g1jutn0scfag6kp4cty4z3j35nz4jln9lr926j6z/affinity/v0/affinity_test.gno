package affinity

import (
	"strings"
	"testing"
)

func TestValidateScope(t *testing.T) {
	cases := []struct {
		scope string
		ok    bool
	}{
		{"", true},
		{"example:", true},
		{"dao:grants_2026-q1", true},
		{strings.Repeat("a", MaxScopeLen), true},
		{strings.Repeat("a", MaxScopeLen+1), false},
		{"Example", false},
		{"a/b", false},
		{"a b", false},
		{"emoji:❤", false},
		{"[x](y)", false},
	}
	for _, c := range cases {
		err := ValidateScope(c.scope)
		if (err == nil) != c.ok {
			t.Errorf("ValidateScope(%q) = %v, want ok=%v", c.scope, err, c.ok)
		}
	}
}

func TestValidateWeight(t *testing.T) {
	cases := []struct {
		w  int
		ok bool
	}{
		{0, true},
		{MinWeight, true},
		{MaxWeight, true},
		{MinWeight - 1, false},
		{MaxWeight + 1, false},
	}
	for _, c := range cases {
		err := ValidateWeight(c.w)
		if (err == nil) != c.ok {
			t.Errorf("ValidateWeight(%d) = %v, want ok=%v", c.w, err, c.ok)
		}
	}
}

func TestMutualOf(t *testing.T) {
	cases := []struct {
		ab, ba, want int
		vetoed       bool
	}{
		{80, 30, 30, false},
		{30, 80, 30, false},
		{100, 100, 100, false},
		{80, 0, 0, false},
		{0, 0, 0, false},
		{80, -1, 0, true},
		{-50, 90, 0, true},
	}
	for _, c := range cases {
		if got := MutualOf(c.ab, c.ba); got != c.want {
			t.Errorf("MutualOf(%d, %d) = %d, want %d", c.ab, c.ba, got, c.want)
		}
		if got := Vetoed(c.ab, c.ba); got != c.vetoed {
			t.Errorf("Vetoed(%d, %d) = %v, want %v", c.ab, c.ba, got, c.vetoed)
		}
	}
}
