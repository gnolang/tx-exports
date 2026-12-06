package taverncircles

import (
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	"chain"
)

const testContribution int64 = 5000000 // 5 GNOT

func resetTestState() {
	circles = avl.Tree{}
	savers = avl.Tree{}
	nextID = 0
	totalPots = 0
	// The realm starts empty; helpers credit it with each OriginSend
	// amount, modeling the keeper transfer on a real MsgCall.
}

// SetRealm mutates the *current frame's* cur, so user-call contexts
// are prepared inline in the same frame that calls cross(cur).

func joinAs(cur realm, addr address, id int) {
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution * 2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution * 2}})
	Join(cross(cur), id)
}

func contributeAs(cur realm, addr address, id int) {
	testing.SetRealm(testing.NewUserRealm(addr))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution}})
	Contribute(cross(cur), id)
}

// startCircle creates a circle and fills it, returning member addresses
// in join order (creator first).
func startCircle(cur realm, names ...string) (int, []address) {
	var addrs []address
	for _, n := range names {
		addrs = append(addrs, testutils.TestAddress(n))
	}
	testing.SetRealm(testing.NewUserRealm(addrs[0]))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution * 2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution * 2}})
	id := CreateCircle(cross(cur), "Test Circle", testContribution, len(names), 24)
	for _, a := range addrs[1:] {
		joinAs(cur, a, id)
	}
	return id, addrs
}

func TestLifecycleHappyPath(cur realm, t *testing.T) {
	resetTestState()
	id, m := startCircle(cur, "alice", "bob", "carol")
	c := mustCircle(id)

	// Circle auto-started at cap; round 0 pot (prepaid) went to creator.
	uassert.Equal(t, StatusActive, c.status)
	uassert.Equal(t, 1, c.potsPaid)
	uassert.Equal(t, 1, c.round)
	uassert.Equal(t, int64(15000000), c.paidOut)
	uassert.Equal(t, int64(15000000), peekStats(m[0]).received)

	// Round 1: everyone contributes, bob receives.
	for _, a := range m {
		contributeAs(cur, a, id)
	}
	uassert.Equal(t, 2, c.potsPaid)
	uassert.Equal(t, int64(15000000), peekStats(m[1]).received)

	// Round 2: everyone contributes, carol receives, circle completes.
	for _, a := range m {
		contributeAs(cur, a, id)
	}
	uassert.Equal(t, StatusCompleted, c.status)
	uassert.Equal(t, 3, c.potsPaid)
	// 3 pots (45M) + 3 bonds returned (15M) = 60M out; nothing stranded.
	uassert.Equal(t, int64(60000000), c.paidOut)
	uassert.Equal(t, int64(0), c.reliefPool)
	for i := range m {
		uassert.Equal(t, int64(0), c.bond[i])
		uassert.Equal(t, int64(0), c.arrears[i])
		uassert.Equal(t, 1, peekStats(m[i]).completed)
		uassert.Equal(t, 2, peekStats(m[i]).paid) // rounds 1-2; round 0 was prepaid
	}
	uassert.Equal(t, int64(45000000), TotalPotsPaid())
}

func TestDefaultCatchUpAndRelief(cur realm, t *testing.T) {
	resetTestState()
	id, m := startCircle(cur, "alice", "bob", "carol", "dave")
	c := mustCircle(id)
	uassert.Equal(t, int64(20000000), c.paidOut) // round 0 pot to alice

	// Round 1: dave does not pay; deadline passes; bob closes the round.
	contributeAs(cur, m[0], id)
	contributeAs(cur, m[1], id)
	contributeAs(cur, m[2], id)
	c.roundEndsAt = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(m[1]))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	CloseRound(cross(cur), id)

	// Bob (round 1 recipient) got the short pot; dave owes arrears.
	uassert.Equal(t, int64(15000000), peekStats(m[1]).received)
	uassert.Equal(t, int64(5000000), c.arrears[3])
	uassert.Equal(t, int64(5000000), c.owed[1])
	uassert.Equal(t, 1, c.defaults[3])
	uassert.Equal(t, 2, c.round)

	// Dave catches up: 5M arrears + 0.5M penalty. Bob is compensated,
	// the penalty lands in the relief pool.
	testing.SetRealm(testing.NewUserRealm(m[3]))
	testing.SetOriginSend(chain.Coins{{"ugnot", 5500000}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", 5500000}})
	CatchUp(cross(cur), id)
	uassert.Equal(t, int64(0), c.arrears[3])
	uassert.Equal(t, int64(0), c.owed[1])
	uassert.Equal(t, int64(500000), c.reliefPool)

	// Rounds 2 and 3 run clean; circle completes.
	for _, a := range m {
		contributeAs(cur, a, id)
	}
	for _, a := range m {
		contributeAs(cur, a, id)
	}
	uassert.Equal(t, StatusCompleted, c.status)
	// In: joins 40M + round1 15M + catchup 5.5M + rounds 2-3 40M = 100.5M.
	// Out: pots 75M + compensation 5M + bonds 20M + relief 0.5M = 100.5M.
	uassert.Equal(t, int64(100500000), c.paidOut)
	uassert.Equal(t, int64(0), c.reliefPool)
	for i := range m {
		uassert.Equal(t, int64(0), c.bond[i])
	}
}

func TestBondSlashCoversEarlyRecipientDefault(cur realm, t *testing.T) {
	resetTestState()
	id, m := startCircle(cur, "alice", "bob", "carol")
	c := mustCircle(id)
	// Alice already received the round 0 pot. In round 1 she defaults —
	// the classic ROSCA failure the bond exists for.
	contributeAs(cur, m[1], id)
	contributeAs(cur, m[2], id)
	c.roundEndsAt = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(m[2]))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	CloseRound(cross(cur), id)
	uassert.Equal(t, int64(5000000), c.arrears[0])
	uassert.Equal(t, int64(5000000), c.owed[1])

	// Round 2: alice pays her round contribution but never catches up.
	for _, a := range m {
		contributeAs(cur, a, id)
	}
	uassert.Equal(t, StatusCompleted, c.status)
	// Alice's 5M bond was slashed to compensate bob; bob and carol got
	// their bonds back.
	uassert.Equal(t, int64(0), c.bond[0])
	uassert.Equal(t, int64(0), c.owed[1])
	uassert.Equal(t, int64(0), c.arrears[0])
	// Pots 15+10+15=40M, compensation 5M, bonds returned 10M.
	uassert.Equal(t, int64(55000000), c.paidOut)
}

func TestGuards(cur realm, t *testing.T) {
	resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	mallory := testutils.TestAddress("mallory")

	// Bad parameters abort.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution*2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution*2}})
	uassert.AbortsWithMessage(t, cur, "member cap must be between 3 and 20", func() {
		CreateCircle(cross(cur), "Bad Cap", testContribution, 2, 24)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution*2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution*2}})
	id := CreateCircle(cross(cur), "Guard Circle", testContribution, 3, 24)

	// Wrong join amount aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution}})
	uassert.AbortsWithMessage(t, cur, "exact ugnot payment required", func() {
		Join(cross(cur), id)
	})

	joinAs(cur, bob, id)

	// Double join aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution*2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution*2}})
	uassert.AbortsWithMessage(t, cur, "already a member", func() {
		Join(cross(cur), id)
	})

	// Non-member cannot contribute (circle not active yet either).
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution}})
	uassert.AbortsWithMessage(t, cur, "circle is not active", func() {
		Contribute(cross(cur), id)
	})

	carol := testutils.TestAddress("carol")
	joinAs(cur, carol, id) // starts the circle

	// Non-member contribute aborts.
	testing.SetRealm(testing.NewUserRealm(mallory))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution}})
	uassert.AbortsWithMessage(t, cur, "not a member", func() {
		Contribute(cross(cur), id)
	})

	// Double contribution aborts.
	contributeAs(cur, alice, id)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution}})
	uassert.AbortsWithMessage(t, cur, "already paid this round", func() {
		Contribute(cross(cur), id)
	})

	// Closing before the deadline aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsWithMessage(t, cur, "round deadline not reached", func() {
		CloseRound(cross(cur), id)
	})

	// Unknown circle aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsWithMessage(t, cur, "unknown circle id", func() {
		Join(cross(cur), 999)
	})
}

func TestCancelAndLeave(cur realm, t *testing.T) {
	resetTestState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", testContribution*2}})
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"), chain.Coins{{"ugnot", testContribution*2}})
	id := CreateCircle(cross(cur), "Cancel Circle", testContribution, 4, 24)
	joinAs(cur, bob, id)

	// Bob leaves; his slot frees and stats unwind.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	Leave(cross(cur), id)
	c := mustCircle(id)
	uassert.Equal(t, 1, len(c.members))
	uassert.Equal(t, 0, peekStats(bob).joined)

	// Creator cannot leave, but can cancel.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsWithMessage(t, cur, "creator must cancel instead of leaving", func() {
		Leave(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsWithMessage(t, cur, "only the creator can cancel", func() {
		CancelCircle(cross(cur), id)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	CancelCircle(cross(cur), id)
	uassert.Equal(t, StatusCancelled, c.status)
	uassert.Equal(t, 0, peekStats(alice).joined)
}

func TestRender(cur realm, t *testing.T) {
	resetTestState()
	id, m := startCircle(cur, "alice", "bob", "carol")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Circles"))
	uassert.True(t, strings.Contains(home, "Test Circle"))

	detail := Render("circle/1")
	uassert.True(t, strings.Contains(detail, "Members (payout order)"))
	uassert.True(t, strings.Contains(detail, "Round: **2 of 3**"))

	how := Render("how")
	uassert.True(t, strings.Contains(how, "rotating savings circle"))

	saver := Render("saver/" + m[0].String())
	uassert.True(t, strings.Contains(saver, "Circles joined: 1"))

	lb := Render("leaderboard")
	uassert.True(t, strings.Contains(lb, "Most reliable savers"))

	uassert.True(t, strings.Contains(Render("circle/999"), "404"))
	uassert.True(t, strings.Contains(Render("nonsense"), "404"))
	_ = id
}
