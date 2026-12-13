package riddle

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// --- happy path ----------------------------------------------------------------

func TestPostAndSolve(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(1)

	h, err := Post(
		"Which has many keys yet opens no lock?",
		"alice",
		"a piano has keys but no doors",
		"a piano",
	)
	uassert.NoError(t, err)
	uassert.Equal(t, len(h), 32)

	// round is open and retrievable
	r := GetRound(h)
	uassert.NotNil(t, r)
	uassert.Equal(t, r.Status, "open")
	uassert.Equal(t, r.Answer, "a piano")

	// bob (a different user realm) solves with the correct answer
	testing.SetRealm(testing.NewUserRealm(bob))
	point, err := Solve(h, "a piano")
	uassert.NoError(t, err)
	uassert.Equal(t, point, 1)

	// round is now marked solved
	r = GetRound(h)
	uassert.Equal(t, r.Status, "solved")
	uassert.True(t, len(r.SolvedBy) > 0)
	uassert.Equal(t, r.SolvedBy, bob.String())
}

// --- verification ----------------------------------------------------------------

func TestWrongAnswerFailsVerify(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(2)

	h, err := Post(
		"I speak without a mouth and hear without ears. What am I?",
		"alice",
		"an echo has no sound of its own",
		"echo",
	)
	uassert.NoError(t, err)

	// a wrong answer does NOT verify against the commit hash
	_, err = Solve(h, "a duck")
	uassert.Error(t, err)
	uassert.Equal(t, err.Error(), ErrNotVerified.Error())

	// and the round stays open for a correct answer
	testing.SetRealm(testing.NewUserRealm(bob))
	point, err := Solve(h, "echo")
	uassert.NoError(t, err)
	uassert.Equal(t, point, 1)
}

func TestDoubleSolveFails(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(3)

	h, err := Post("What has one eye but cannot see?", "alice", "a needle", "a needle")
	uassert.NoError(t, err)
	_, err = Solve(h, "a needle")
	uassert.NoError(t, err)

	// second solve by another user is rejected
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = Solve(h, "a needle")
	uassert.Error(t, err)
	uassert.Equal(t, err.Error(), ErrAlreadySolved.Error())
}

func TestUnknownHashFails(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err := Solve("00112233445566778899001122334455", "x")
	uassert.Error(t, err)
	uassert.Equal(t, err.Error(), ErrUnknownHash.Error())
}

// --- commit-reveal: hash binds (answer, who, block) -------------------------------

func TestCommitHashIsSensitiveToInputs(cur realm, t *testing.T) {
	b := uint64(42)
	h1 := commitOf("echo", "alice", b)
	h2 := commitOf("echo", "bob", b)     // different who
	h3 := commitOf("wind", "alice", b)   // different answer
	h4 := commitOf("echo", "alice", b+1) // different block
	uassert.NotEqual(t, h1, h2)
	uassert.NotEqual(t, h1, h3)
	uassert.NotEqual(t, h1, h4)
	uassert.Equal(t, len(h1), 32)
}

// --- leaderboard -------------------------------------------------------------------

func TestLeaderboardOrdering(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	testing.SetHeight(10)
	h1, _ := Post("Q1: many keys no lock?", "alice", "piano reason", "piano")
	testing.SetHeight(11)
	h2, _ := Post("Q2: has one eye no sight?", "alice", "needle reason", "a needle")
	testing.SetHeight(12)
	h3, _ := Post("Q3: falls but never breaks?", "alice", "water reason", "water")

	// alice solves her own first round
	_, err := Solve(h1, "piano")
	uassert.NoError(t, err)

	// bob solves the second and third
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = Solve(h2, "a needle")
	uassert.NoError(t, err)
	_, err = Solve(h3, "water")
	uassert.NoError(t, err)

	lb := Leaderboard()
	uassert.Equal(t, len(lb), 2)
	// bob and alice both have 2 solves; bob's most recent (block 12)
	// beats alice's (block 10) on the tiebreaker
	uassert.Equal(t, lb[0].Rank, 1)
	uassert.Equal(t, lb[0].Who, bob.String())
	uassert.Equal(t, lb[1].Rank, 2)
	uassert.Equal(t, lb[1].Who, alice.String())
}

// --- render -------------------------------------------------------------------------

func TestRenderHome(cur realm, t *testing.T) {
	page := Render("")
	uassert.True(t, len(page) > 500)
	uassert.True(t, contains(page, `<h1>🔮 riddle</h1>`))
	uassert.True(t, contains(page, `How it works`))
	uassert.True(t, contains(page, `<h2>Leaderboard</h2>`))
}

func TestRenderWithRound(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(99)
	h, err := Post("Many keys, no lock?", "alice", "a piano", "piano")
	uassert.NoError(t, err)
	page := Render("s/" + h)
	uassert.True(t, contains(page, h))
	uassert.True(t, contains(page, "Many keys, no lock?"))
}

func TestRenderUnknownSubpath(cur realm, t *testing.T) {
	page := Render("xyz")
	uassert.True(t, contains(page, "404"))
}

// contains is a tiny substring helper.
func contains(haystack, needle string) bool {
	if len(needle) == 0 {
		return true
	}
	for i := 0; i+len(needle) <= len(haystack); i++ {
		if haystack[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}