package sealed2

import "testing"

func TestScore(t *testing.T) {
	cases := [][3]string{
		{"crane", "crane", "GGGGG"},
		{"slate", "crane", "..G.G"},
		{"eerie", "crane", "..Y.G"},
		{"abcde", "vwxyz", "....."},
	}
	for _, c := range cases {
		if got := Score(c[0], c[1]); got != c[2] {
			t.Fatalf("Score(%s,%s)=%s want %s", c[0], c[1], got, c[2])
		}
	}
}
