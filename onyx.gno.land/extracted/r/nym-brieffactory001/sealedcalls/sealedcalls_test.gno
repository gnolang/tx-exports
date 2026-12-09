package sealedcalls

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = address("g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq")
	bob   = address("g1ackfgr8h9wj9uw3fp96uf9q2tq9at3w4gdd7ec")
	carol = address("g1nl5s2pvsrtvpw4ze6hy47dy7ncaewn9r7kk2ml")
)

func reset() {
	questions = newTree()
	stats = newTree()
	nextID = 1
	activity = nil
}


func TestBrier(t *testing.T) {
	uassert.Equal(t, int64(0), Brier(100, true))
	uassert.Equal(t, int64(10000), Brier(0, true))
	uassert.Equal(t, int64(2500), Brier(50, false))
	uassert.Equal(t, int64(900), Brier(70, true))
	uassert.Equal(t, int64(4900), Brier(70, false))
	uassert.Equal(t, "0.0900", fmtBrier(900))
	uassert.Equal(t, "1.0000", fmtBrier(10000))
	uassert.Equal(t, "−0.7500", fmtEdge(-7500))
}

func TestHashCallDeterministic(t *testing.T) {
	h1 := HashCall(1, alice, 70, "correct-horse")
	h2 := HashCall(1, alice, 70, "correct-horse")
	uassert.Equal(t, h1, h2)
	uassert.Equal(t, 64, len(h1))
	// matches `printf 'sealedcalls:v1:1:<alice>:70:correct-horse' | sha256sum`
	uassert.Equal(t, "2f237c24a6e31944ccdba152430d11d1a41a191925f9a2efe85af5ac31980d11", h1)
	uassert.NotEqual(t, h1, HashCall(1, bob, 70, "correct-horse"))
	uassert.NotEqual(t, h1, HashCall(2, alice, 70, "correct-horse"))
	uassert.NotEqual(t, h1, HashCall(1, alice, 71, "correct-horse"))
}

func TestFullLifecycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Ask(cross(cur), "Will it rain in Woodbridge tomorrow?", 20, 20)
	urequire.Equal(t, uint64(1), id)

	// the author can't forecast on their own question
	uassert.AbortsContains(t, cur, "cannot forecast", func() {
		Commit(cross(cur), id, HashCall(id, carol, 99, "carolsalt1"))
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, HashCall(id, alice, 80, "alicesalt1"))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, HashCall(id, bob, 30, "bobsalt123"))

	// reveals and resolution are blocked while the commit window is open
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "too early", func() {
		Reveal(cross(cur), id, 80, "alicesalt1")
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "commit window is open", func() {
		Resolve(cross(cur), id, true)
	})

	testing.SkipHeights(21)

	// late commits are refused
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "commit window closed", func() {
		Commit(cross(cur), id, HashCall(id, alice, 99, "alicesalt1"))
	})
	// a wrong probability or salt does not match the seal
	uassert.AbortsContains(t, cur, "does not match", func() {
		Reveal(cross(cur), id, 81, "alicesalt1")
	})
	uassert.AbortsContains(t, cur, "does not match", func() {
		Reveal(cross(cur), id, 80, "wrongsalt1")
	})
	Reveal(cross(cur), id, 80, "alicesalt1")
	uassert.AbortsContains(t, cur, "already revealed", func() {
		Reveal(cross(cur), id, 80, "alicesalt1")
	})

	// only the author resolves
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the question author", func() {
		Resolve(cross(cur), id, false)
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	Resolve(cross(cur), id, true)

	s := GetStats(alice)
	uassert.Equal(t, 1, s.Scored)
	uassert.Equal(t, int64(400), s.BrierSum) // (80-100)^2
	uassert.Equal(t, int64(2100), s.EdgeSum)

	// bob never reveals; finalize too early is refused
	uassert.AbortsContains(t, cur, "reveal window still open", func() {
		Finalize(cross(cur), id)
	})
	testing.SkipHeights(25)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "reveal window closed", func() {
		Reveal(cross(cur), id, 30, "bobsalt123")
	})
	Finalize(cross(cur), id)
	b := GetStats(bob)
	uassert.Equal(t, 1, b.Ghosted)
	uassert.Equal(t, int64(WorstBrier), b.BrierSum)
	uassert.Equal(t, int64(-7500), b.EdgeSum)

	page := Render("")
	uassert.True(t, strings.Contains(page, "Sealed Calls"))
	uassert.True(t, strings.Contains(page, "Will it rain"))
	board := Render("board")
	uassert.True(t, strings.Index(board, alice.String()) < strings.Index(board, bob.String()), "alice ranks above bob")
	q := Render("q/1")
	uassert.True(t, strings.Contains(q, "80% YES"))
	uassert.True(t, strings.Contains(q, "never revealed"))
}

func TestLateRevealAfterResolveIsScored(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Ask(cross(cur), "Late reveal test", 10, 50)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, HashCall(id, alice, 10, "alicesalt1"))
	testing.SkipHeights(11)
	testing.SetRealm(testing.NewUserRealm(carol))
	Resolve(cross(cur), id, false)
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, 10, "alicesalt1")
	uassert.Equal(t, int64(100), GetStats(alice).BrierSum)
}

func TestResealReplacesCommitment(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Ask(cross(cur), "Reseal test", 10, 10)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, HashCall(id, alice, 40, "alicesalt1"))
	Commit(cross(cur), id, HashCall(id, alice, 60, "alicesalt1"))
	uassert.Equal(t, 1, GetStats(alice).Sealed)
	testing.SkipHeights(11)
	uassert.AbortsContains(t, cur, "does not match", func() {
		Reveal(cross(cur), id, 40, "alicesalt1")
	})
	Reveal(cross(cur), id, 60, "alicesalt1")
}

func TestValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "empty", func() { Ask(cross(cur), "   ", 10, 10) })
	uassert.AbortsContains(t, cur, "commitBlocks", func() { Ask(cross(cur), "x", 1, 10) })
	uassert.AbortsContains(t, cur, "revealBlocks", func() { Ask(cross(cur), "x", 10, 1) })
	id := Ask(cross(cur), "ok", 10, 10)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "64 hex", func() { Commit(cross(cur), id, "abc") })
	uassert.AbortsContains(t, cur, "not found", func() { Commit(cross(cur), 99, HashCall(99, bob, 1, "saltsalt")) })
	uassert.PanicsContains(t, cur, "salt", func() { HashCall(1, bob, 50, "short") })
	uassert.PanicsContains(t, cur, "prob", func() { HashCall(1, bob, 101, "saltsalt") })
}

func TestRenderHashPage(t *testing.T) {
	out := Render("hash?id=1&addr=" + alice.String() + "&p=70&salt=correct-horse")
	uassert.True(t, strings.Contains(out, HashCall(1, alice, 70, "correct-horse")))
	uassert.True(t, strings.Contains(out, "func=Commit"))
	bad := Render("hash?id=1&addr=nope&p=70&salt=correct-horse")
	uassert.True(t, strings.Contains(bad, "not a valid g1 address"))
	uassert.True(t, strings.Contains(Render("nope/x"), "Not found"))
}
