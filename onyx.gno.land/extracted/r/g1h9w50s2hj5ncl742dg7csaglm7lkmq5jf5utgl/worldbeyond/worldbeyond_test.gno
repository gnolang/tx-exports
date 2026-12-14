package worldbeyond

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func answerFor(chamber int, player address) int {
	a, b := Params(chamber, player)
	return expected(chamber, a, b)
}

func TestSolveAll(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	for ch := 1; ch <= chambers; ch++ {
		Solve(cross(cur), ch, answerFor(ch, alice))
		uassert.Equal(t, ch, Progress(alice))
	}
	uassert.Equal(t, 1, finishers)

	uassert.AbortsWithMessage(t, cur, "all chambers already solved", func() {
		Solve(cross(cur), 8, 0)
	})
}

func TestRejects(cur realm, t *testing.T) {
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(bob))

	uassert.AbortsWithMessage(t, cur, "wrong answer", func() {
		Solve(cross(cur), 1, answerFor(1, bob)+1)
	})
	uassert.AbortsWithMessage(t, cur, "solve chambers in order", func() {
		Solve(cross(cur), 2, answerFor(2, bob))
	})
	uassert.Equal(t, 0, Progress(bob))
}
