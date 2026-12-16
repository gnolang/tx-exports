package addclaimcheck

import (
	"strings"
	"testing"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck"
)

// run runs sum for 100 steps from 0 with a checkpoint every 10; step bad
// (from 0; -1 for none) adds 1 too much. It returns the checkpoint states and leaves.
func run(bad int) ([][]byte, [][]byte) {
	s := []byte("0")
	states, leaves := [][]byte{s}, [][]byte{claimcheck.Leaf(0, s)}
	for i := 0; i < 100; i++ {
		s = sum{}.Step(i, s)
		if i == bad {
			s = sum{}.Step(0, s)
		}
		if (i+1)%10 == 0 {
			states, leaves = append(states, s), append(leaves, claimcheck.Leaf((i+1)/10, s))
		}
	}
	return states, leaves
}

func TestOnlyTheWrongClaimIsStruck(t *testing.T) {
	poster := address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	for _, bad := range []int{-1, 42} {
		states, leaves := run(bad)
		if bad < 0 && string(states[10]) != "5050" {
			t.Fatalf("100 steps of sum end at %s, not 5050", states[10])
		}
		id := book.Post(claimcheck.Post{Topic: "test/" + string(states[10]), Poster: poster, Height: 1, Start: []byte("0"),
			Final: states[10], Steps: 100, Every: 10, Leaves: leaves, Parent: -1})
		for c := 0; c < 10; c++ {
			v := book.Check(id, c, states[c], claimcheck.Proof(leaves, c), leaves[c+1], claimcheck.Proof(leaves, c+1), sum{}, 2, poster)
			if want := bad >= 0 && c == bad/10; v.Struck != want || v.Agreed == want {
				t.Fatalf("bad step %d, interval %d: struck %v, agreed %v", bad, c, v.Struck, v.Agreed)
			}
		}
		if want := map[bool]string{true: claimcheck.Struck, false: claimcheck.Open}[bad >= 0]; book.Status(id, 2) != want {
			t.Fatalf("bad step %d: status %s, want %s", bad, book.Status(id, 2), want)
		}
	}
}

func TestRenderLinksTheSourceAndTheTest(t *testing.T) {
	page := Render("")
	for _, want := range []string{"addclaimcheck_test.gno", "addclaimcheck.gno", "/checked/ecology", "/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck"} {
		if !strings.Contains(page, want) {
			t.Fatalf("Render lacks %q", want)
		}
	}
}
