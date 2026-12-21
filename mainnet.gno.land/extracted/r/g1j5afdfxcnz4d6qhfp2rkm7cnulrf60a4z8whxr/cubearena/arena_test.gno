package cubearena

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1j5afdfxcnz4d6qhfp2rkm7cnulrf60a4z8whxr/cube"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

// inverse of the scramble: a guaranteed (long) solution.
func inverse(seq string) string {
	m := cube.MustParse(seq)
	inv := make([]cube.Move, len(m))
	for i, x := range m {
		inv[len(m)-1-i] = cube.Move{Face: x.Face, Turns: 4 - x.Turns}
	}
	return cube.Join(inv)
}

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoins(a).AmountOf("ugnot")
}

func TestFullRound(cur realm, t *testing.T) {
	pkg := chain.PackageAddress("gno.land/r/g1j5afdfxcnz4d6qhfp2rkm7cnulrf60a4z8whxr/cubearena")

	// Alice opens a round sponsored with 5 GNOT; entry fee 1 GNOT.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5_000_000}})
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", 5_000_000}})
	id := OpenRound(cross(cur), "Test cup", 2, 2, 1_000_000)
	uassert.Equal(t, 1, id)
	sc, state := ScrambleState(id)
	uassert.Equal(t, 25, len(cube.MustParse(sc)))
	uassert.False(t, cube.IsSolved(state))

	long := inverse(sc) // 25 moves
	// A shorter "solution": scramble inverse with a no-op pair inserted is longer,
	// so build Bob's as a 27-move valid solve (R R' appended) and Carol's as the 25-move one.
	bobSol := long + " R R'"
	carolSol := long

	// Bob commits first, Carol second; each pays the 1 GNOT fee.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", 1_000_000}})
	Commit(cross(cur), id, CommitHash(id, bobSol, "bobsalt123", bob))

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1_000_000}})
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", 1_000_000}})
	Commit(cross(cur), id, CommitHash(id, carolSol, "carolsalt9", carol))

	// wrong fee is rejected
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 10}})
	uassert.AbortsWithMessage(t, cur, "entry fee is 1000000ugnot", func() {
		Commit(cross(cur), id, CommitHash(id, long, "alicesalt1", alice))
	})
	testing.SetOriginSend(nil)

	// reveals are not allowed during commit
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "not in reveal window", func() {
		Reveal(cross(cur), id, bobSol, "bobsalt123")
	})

	testing.SkipHeights(25) // > 2 minutes

	// commits are closed now
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "commit window closed", func() {
		Commit(cross(cur), id, CommitHash(id, long, "alicesalt1", alice))
	})

	// wrong salt fails the hash check
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "reveal does not match commitment", func() {
		Reveal(cross(cur), id, bobSol, "wrongsalt1")
	})
	uassert.Equal(t, 27, Reveal(cross(cur), id, bobSol, "bobsalt123"))

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, 25, Reveal(cross(cur), id, carolSol, "carolsalt9"))

	// cannot finalize early
	uassert.AbortsWithMessage(t, cur, "reveal window still open", func() { Finalize(cross(cur), id) })

	testing.SkipHeights(25)
	before := balance(carol)
	testing.SetRealm(testing.NewUserRealm(bob)) // anyone can finalize
	w := Finalize(cross(cur), id)
	uassert.Equal(t, carol, w)
	uassert.Equal(t, before+7_000_000, balance(carol))

	out := Render("round/1")
	uassert.True(t, strings.Contains(out, "🏆 winner"), "winner shown")
	home := Render("")
	uassert.True(t, strings.Contains(home, "Leaderboard"))
	uassert.True(t, strings.Contains(Render("round/1?moves="+strings.ReplaceAll(carolSol, " ", "+")), "SOLVED"), "preview solved")
}

func TestInvalidSolutionRejected(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := OpenRound(cross(cur), "No prize", 2, 2, 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, CommitHash(id, "R U", "saltsalt", bob))
	testing.SkipHeights(25)
	uassert.AbortsWithMessage(t, cur, "those moves do not solve the scramble", func() {
		Reveal(cross(cur), id, "R U", "saltsalt")
	})
	testing.SkipHeights(25)
	// no solves: pot (0) returns to creator, no winner
	uassert.Equal(t, address(""), Finalize(cross(cur), id))
}

func TestCopiedCommitmentUseless(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenRound(cross(cur), "Copy test", 2, 2, 0)
	_, state := ScrambleState(id)
	sc, _ := ScrambleState(id)
	sol := inverse(sc)
	_ = state
	h := CommitHash(id, sol, "secretsalt", alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, h)
	testing.SetRealm(testing.NewUserRealm(bob)) // Bob copies Alice's hash from the chain
	Commit(cross(cur), id, h)
	testing.SkipHeights(25)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, sol, "secretsalt")
	// Bob even learns Alice's moves and salt from her reveal, but the hash binds her address.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "reveal does not match commitment", func() {
		Reveal(cross(cur), id, sol, "secretsalt")
	})
}

func TestWindowBounds(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "windows must be between 2 minutes and 7 days", func() {
		OpenRound(cross(cur), "bad", 1, 5, 0)
	})
}

// The commitment must match tools/commit.py byte for byte.
func TestCommitHashMatchesPythonTool(t *testing.T) {
	h := CommitHash(3, "R U  R'", "saltsalt", address("g1vcx5jucedrvyr8wr9u5y69zw5eq6u779k54stc"))
	uassert.Equal(t, "896e4c8e3a8f86c45992c11958488a7cb17133c3b497e50ab3b13db62d78fe9f", h)
}
