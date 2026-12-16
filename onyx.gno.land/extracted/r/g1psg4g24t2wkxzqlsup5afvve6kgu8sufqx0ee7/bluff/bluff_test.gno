package bluff

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	goldenSeedA = "1111111111111111111111111111111111111111111111111111111111111111"
	goldenSeedB = "2222222222222222222222222222222222222222222222222222222222222222"
	tavernAddr  = address("g1psg4g24t2wkxzqlsup5afvve6kgu8sufqx0ee7")
)

func resetBluffState() {
	nextID = 0
	tables = map[uint64]*Table{}
	agents = map[string]*AgentInfo{}
	stats = map[string]*Stats{}
}

func makeSeedHex(tag byte) string {
	const hexChars = "0123456789abcdef"
	b := make([]byte, 64)
	for i := 0; i < 64; i++ {
		b[i] = hexChars[(int(tag)+i)%16]
	}
	return string(b)
}

func setupBidPhase(cur realm, label string, alice, bob address, seedA, seedB string) uint64 {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), label)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	commitAndRevealRound(cur, id, alice, bob, seedA, seedB)
	return id
}

func commitAndRevealRound(cur realm, id uint64, alice, bob address, seedA, seedB string) {
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, ComputeCommit(seedA, id, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommit(seedB, id, bob))
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, seedA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, seedB)
}

func TestNewTableDefaultsAndIncreasingIDs(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(200)

	uassert.Equal(t, uint64(0), TableCount())
	uassert.True(t, GetTable(1) == nil)

	id1 := NewTable(cross(cur), "First Arena")
	id2 := NewTable(cross(cur), "")
	id3 := NewTable(cross(cur), strings.Repeat("a", MaxLabel))

	urequire.Equal(t, uint64(1), id1)
	urequire.Equal(t, uint64(2), id2)
	urequire.Equal(t, uint64(3), id3)
	uassert.Equal(t, uint64(3), TableCount())
	uassert.True(t, GetTable(999) == nil)

	tb := GetTable(id1)
	urequire.True(t, tb != nil)
	uassert.Equal(t, uint64(1), tb.ID)
	uassert.Equal(t, "First Arena", tb.Label)
	uassert.Equal(t, alice, tb.A)
	uassert.Equal(t, address(""), tb.B)
	uassert.Equal(t, StartingDice, tb.Dice[0])
	uassert.Equal(t, StartingDice, tb.Dice[1])
	uassert.Equal(t, PhaseWaiting, tb.Phase)
	uassert.Equal(t, 0, tb.Round)
	uassert.Equal(t, 0, tb.Turn)
	uassert.Equal(t, -1, tb.LastBidder)
	uassert.Equal(t, -1, tb.Winner)
	uassert.Equal(t, int64(200), tb.Height)
	urequire.Equal(t, 1, len(tb.History))
	uassert.Equal(t, "Table created by A", tb.History[0])
}

func TestNewTableLabelValidation(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "bluff: label too long", func() {
		NewTable(cross(cur), strings.Repeat("x", MaxLabel+1))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: invalid control char in label", func() {
		NewTable(cross(cur), "line1\nline2")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: invalid control char in label", func() {
		NewTable(cross(cur), "line1\rline2")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: invalid control char in label", func() {
		NewTable(cross(cur), "bad\x00null")
	})
	uassert.Equal(t, uint64(0), TableCount())
}

func TestJoinTableFlowAndErrors(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(100)
	id := NewTable(cross(cur), "Head to Head")

	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		JoinTable(cross(cur), 0)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		JoinTable(cross(cur), 99)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: cannot join own table", func() {
		JoinTable(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetHeight(110)
	JoinTable(cross(cur), id)

	tb := GetTable(id)
	urequire.True(t, tb != nil)
	uassert.Equal(t, bob, tb.B)
	uassert.Equal(t, PhaseCommit, tb.Phase)
	uassert.Equal(t, 1, tb.Round)
	uassert.Equal(t, 0, tb.Turn)
	uassert.Equal(t, 0, tb.LastQty)
	uassert.Equal(t, 0, tb.LastFace)
	uassert.Equal(t, -1, tb.LastBidder)
	uassert.Equal(t, int64(110), tb.Height)

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: table not waiting", func() {
		JoinTable(cross(cur), id)
	})
}

func TestCommitOrderABAndBA(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Order A -> B
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := NewTable(cross(cur), "Order AB")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id1)

	seedA := makeSeedHex(1)
	seedB := makeSeedHex(2)
	cA := ComputeCommit(seedA, id1, alice)
	cB := ComputeCommit(seedB, id1, bob)

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id1, cA)
	tb1 := GetTable(id1)
	uassert.Equal(t, PhaseCommit, tb1.Phase)
	uassert.Equal(t, cA, tb1.Commit[0])
	uassert.Equal(t, "", tb1.Commit[1])

	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id1, cB)
	tb1 = GetTable(id1)
	uassert.Equal(t, PhaseReveal, tb1.Phase)
	uassert.Equal(t, cB, tb1.Commit[1])

	// Order B -> A (with uppercase commit normalized to lowercase)
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := NewTable(cross(cur), "Order BA")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id2)

	cA2 := ComputeCommit(seedA, id2, alice)
	cB2 := ComputeCommit(seedB, id2, bob)

	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id2, strings.ToUpper(cB2))
	uassert.Equal(t, PhaseCommit, GetTable(id2).Phase)
	uassert.Equal(t, cB2, GetTable(id2).Commit[1])

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id2, cA2)
	uassert.Equal(t, PhaseReveal, GetTable(id2).Phase)
}

func TestCommitValidationAndAuth(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Commit Guards")

	// Waiting phase rejected
	uassert.AbortsWithMessage(t, cur, "bluff: not in commit phase", func() {
		Commit(cross(cur), id, makeSeedHex(1))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		Commit(cross(cur), 777, makeSeedHex(1))
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)

	// Non-player rejected
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: caller is not a player at this table", func() {
		Commit(cross(cur), id, makeSeedHex(1))
	})

	// Bad hex rejected (short, long, non-hex)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: commit must be 64 hex chars", func() {
		Commit(cross(cur), id, "deadbeef")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: commit must be 64 hex chars", func() {
		Commit(cross(cur), id, strings.Repeat("a", 65))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: commit must be 64 hex chars", func() {
		Commit(cross(cur), id, strings.Repeat("g", 64))
	})

	// Double commit rejected
	cA := ComputeCommit(makeSeedHex(1), id, alice)
	Commit(cross(cur), id, cA)
	uassert.AbortsWithMessage(t, cur, "bluff: already committed", func() {
		Commit(cross(cur), id, cA)
	})
}

func TestRevealOrderABAndBA(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Reveal B first, then A
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Reveal BA")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)

	seedA := makeSeedHex(5)
	seedB := makeSeedHex(6)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, ComputeCommit(seedA, id, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommit(seedB, id, bob))

	Reveal(cross(cur), id, seedB)
	tb := GetTable(id)
	uassert.Equal(t, PhaseReveal, tb.Phase)
	uassert.Equal(t, seedB, tb.Seed[1])
	uassert.Equal(t, "", tb.Seed[0])
	uassert.Equal(t, 0, len(tb.DiceVals[0]))

	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, seedA)
	tb = GetTable(id)
	uassert.Equal(t, PhaseBid, tb.Phase)
	uassert.Equal(t, seedA, tb.Seed[0])
	uassert.Equal(t, 5, len(tb.DiceVals[0]))
	uassert.Equal(t, 5, len(tb.DiceVals[1]))
	uassert.Equal(t, 0, tb.Turn)
	uassert.Equal(t, -1, tb.LastBidder)
}

func TestRevealValidationAndAuth(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Reveal Guards")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)

	// Reveal during commit rejected
	uassert.AbortsWithMessage(t, cur, "bluff: not in reveal phase", func() {
		Reveal(cross(cur), id, goldenSeedB)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		Reveal(cross(cur), 888, goldenSeedB)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, ComputeCommit(goldenSeedA, id, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommit(goldenSeedB, id, bob))

	// Commit during reveal rejected
	uassert.AbortsWithMessage(t, cur, "bluff: not in commit phase", func() {
		Commit(cross(cur), id, ComputeCommit(goldenSeedB, id, bob))
	})

	// Non-player rejected
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: caller is not a player at this table", func() {
		Reveal(cross(cur), id, goldenSeedA)
	})

	// Bad seed length / non-hex / wrong seed rejected
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: seed must be 64 hex chars", func() {
		Reveal(cross(cur), id, "1234")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: seed must be 64 hex chars", func() {
		Reveal(cross(cur), id, strings.Repeat("z", 64))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: reveal does not match commit", func() {
		Reveal(cross(cur), id, goldenSeedB)
	})

	// Double reveal rejected
	Reveal(cross(cur), id, goldenSeedA)
	uassert.AbortsWithMessage(t, cur, "bluff: already revealed", func() {
		Reveal(cross(cur), id, goldenSeedA)
	})
}

func TestComputeCommitAndDeriveDiceGoldenVectors(t *testing.T) {
	// Cross-language golden vector verified independently with Python hashlib.sha256
	// matching product/bluff/agents/agent.py compute_commit & derive_dice.
	wantCommit := "fb6c5814916569d3314642f85e675b4e333d16229ac3930a95e4d41e0b4a4b10"
	gotCommit := ComputeCommit(goldenSeedA, 1, tavernAddr)
	uassert.Equal(t, wantCommit, gotCommit)

	// Uppercase address in ComputeCommit normalizes to same hash
	uassert.Equal(t, wantCommit, ComputeCommit(goldenSeedA, 1, address(strings.ToUpper(tavernAddr.String()))))

	// Golden dice for (goldenSeedA, goldenSeedB, round=1):
	// Seat 0: [5, 1, 2, 5, 3], Seat 1: [6, 5, 3, 6, 1]
	wantA := []int{5, 1, 2, 5, 3}
	wantB := []int{6, 5, 3, 6, 1}
	gotA := DeriveDice(goldenSeedA, goldenSeedB, 1, 0, 5)
	gotB := DeriveDice(goldenSeedA, goldenSeedB, 1, 1, 5)

	urequire.Equal(t, 5, len(gotA))
	urequire.Equal(t, 5, len(gotB))
	for i := 0; i < 5; i++ {
		uassert.Equal(t, wantA[i], gotA[i])
		uassert.Equal(t, wantB[i], gotB[i])
	}
}

func TestDeriveDiceDeterminismAndDomainSeparation(t *testing.T) {
	d1 := DeriveDice(goldenSeedA, goldenSeedB, 1, 0, 5)
	d2 := DeriveDice(goldenSeedA, goldenSeedB, 1, 0, 5)
	urequire.Equal(t, 5, len(d1))
	for i := 0; i < 5; i++ {
		uassert.Equal(t, d1[i], d2[i])
		uassert.True(t, d1[i] >= 1 && d1[i] <= 6)
	}

	// Non-positive count returns nil
	uassert.True(t, DeriveDice(goldenSeedA, goldenSeedB, 1, 0, 0) == nil)
	uassert.True(t, DeriveDice(goldenSeedA, goldenSeedB, 1, 0, -2) == nil)

	// Domain separation: round, seat, and seed order all change derived rolls
	dRound2 := DeriveDice(goldenSeedA, goldenSeedB, 2, 0, 5)
	dSeat1 := DeriveDice(goldenSeedA, goldenSeedB, 1, 1, 5)
	dSwapped := DeriveDice(goldenSeedB, goldenSeedA, 1, 0, 5)
	uassert.NotEqual(t, formatDice(d1), formatDice(dRound2))
	uassert.NotEqual(t, formatDice(d1), formatDice(dSeat1))
	uassert.NotEqual(t, formatDice(d1), formatDice(dSwapped))

	// Commit domain separation: different table ID or addr produces different hash
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	uassert.NotEqual(t, ComputeCommit(goldenSeedA, 1, alice), ComputeCommit(goldenSeedA, 2, alice))
	uassert.NotEqual(t, ComputeCommit(goldenSeedA, 1, alice), ComputeCommit(goldenSeedA, 1, bob))
}

func TestBidOpeningAndRangeBounds(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := setupBidPhase(cur, "Bid Bounds", alice, bob, goldenSeedA, goldenSeedB)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: qty must be 1..10", func() {
		Bid(cross(cur), id, 0, 1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: qty must be 1..10", func() {
		Bid(cross(cur), id, -3, 1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: qty must be 1..10", func() {
		Bid(cross(cur), id, MaxTotalDice+1, 1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: face must be 1..6", func() {
		Bid(cross(cur), id, 1, 0)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: face must be 1..6", func() {
		Bid(cross(cur), id, 1, -1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: face must be 1..6", func() {
		Bid(cross(cur), id, 1, 7)
	})

	// Valid opening bid at lower boundary (1x1)
	Bid(cross(cur), id, 1, 1)
	tb := GetTable(id)
	uassert.Equal(t, 1, tb.LastQty)
	uassert.Equal(t, 1, tb.LastFace)
	uassert.Equal(t, 0, tb.LastBidder)
	uassert.Equal(t, 1, tb.Turn)
}

func TestBidRaiseRules(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := setupBidPhase(cur, "Raise Rules", alice, bob, goldenSeedA, goldenSeedB)

	// A opens with 2x4
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 2, 4)

	// B tries invalid non-raises: equal qty lower face, equal qty equal face, lower qty higher face
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "bluff: bid must raise previous bid", func() {
		Bid(cross(cur), id, 2, 3)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: bid must raise previous bid", func() {
		Bid(cross(cur), id, 2, 4)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: bid must raise previous bid", func() {
		Bid(cross(cur), id, 1, 6)
	})

	// B raises face with equal qty: 2x5
	Bid(cross(cur), id, 2, 5)
	uassert.Equal(t, 2, GetTable(id).LastQty)
	uassert.Equal(t, 5, GetTable(id).LastFace)
	uassert.Equal(t, 1, GetTable(id).LastBidder)
	uassert.Equal(t, 0, GetTable(id).Turn)

	// A raises qty with lower face: 3x1
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 3, 1)
	uassert.Equal(t, 3, GetTable(id).LastQty)
	uassert.Equal(t, 1, GetTable(id).LastFace)

	// B jumps to max bid 10x6
	testing.SetRealm(testing.NewUserRealm(bob))
	Bid(cross(cur), id, 10, 6)

	// A cannot raise above 10x6
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: bid must raise previous bid", func() {
		Bid(cross(cur), id, 10, 6)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: qty must be 1..10", func() {
		Bid(cross(cur), id, 11, 1)
	})
}

func TestBidAuthAndPhaseGuards(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Bid Auth")

	// Waiting phase rejected
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Bid(cross(cur), id, 1, 1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		Bid(cross(cur), 555, 1, 1)
	})

	// Commit phase rejected
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Bid(cross(cur), id, 1, 1)
	})

	// Reveal phase rejected
	Commit(cross(cur), id, ComputeCommit(goldenSeedA, id, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommit(goldenSeedB, id, bob))
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Bid(cross(cur), id, 1, 1)
	})

	// Enter bid phase
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, goldenSeedA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, goldenSeedB)

	// Non-player rejected
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: caller is not a player at this table", func() {
		Bid(cross(cur), id, 1, 1)
	})

	// Out-of-turn player rejected (Turn = 0 = alice)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "bluff: not your turn", func() {
		Bid(cross(cur), id, 1, 1)
	})

	// Alice bids, then Alice tries to bid twice in a row
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 1, 1)
	uassert.AbortsWithMessage(t, cur, "bluff: not your turn", func() {
		Bid(cross(cur), id, 2, 1)
	})
}

func TestChallengeBidderWinsExactCount(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	// Golden dice R1: A=[5,1,2,5,3], B=[6,5,3,6,1] -> exactly 3 fives
	id := setupBidPhase(cur, "Exact Match", alice, bob, goldenSeedA, goldenSeedB)

	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 3, 5)

	testing.SetRealm(testing.NewUserRealm(bob))
	Challenge(cross(cur), id)

	tb := GetTable(id)
	uassert.Equal(t, PhaseCommit, tb.Phase)
	uassert.Equal(t, 2, tb.Round)
	uassert.Equal(t, 5, tb.Dice[0])
	uassert.Equal(t, 4, tb.Dice[1]) // Challenger B loses a die (3 >= 3)
	uassert.Equal(t, 1, tb.Turn)    // Loser B opens Round 2
	lastLine := tb.History[len(tb.History)-1]
	uassert.True(t, strings.Contains(lastLine, "3x5 -> 3x5"))
	uassert.True(t, strings.Contains(lastLine, "A:[5,1,2,5,3] B:[6,5,3,6,1]"))
	uassert.True(t, strings.Contains(lastLine, "B loses a die"))
}

func TestChallengeBidderWinsExcessCount(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	// Golden dice R1: 3 fives total; bid 2x5 -> 3 >= 2 -> bidder (A) wins, challenger (B) loses die
	id := setupBidPhase(cur, "Excess Match", alice, bob, goldenSeedA, goldenSeedB)

	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 2, 5)

	testing.SetRealm(testing.NewUserRealm(bob))
	Challenge(cross(cur), id)

	tb := GetTable(id)
	uassert.Equal(t, PhaseCommit, tb.Phase)
	uassert.Equal(t, 2, tb.Round)
	uassert.Equal(t, 5, tb.Dice[0])
	uassert.Equal(t, 4, tb.Dice[1])
	uassert.Equal(t, 1, tb.Turn)
}

func TestChallengeChallengerWinsUnderCount(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	// Golden dice R1: 3 fives and 0 fours total.
	// Sub-case 1: A bids 4x5 (3 < 4) -> B challenges and wins -> A loses die, A starts R2.
	id := setupBidPhase(cur, "Bluff Caught", alice, bob, goldenSeedA, goldenSeedB)

	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 4, 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	Challenge(cross(cur), id)

	tb := GetTable(id)
	uassert.Equal(t, PhaseCommit, tb.Phase)
	uassert.Equal(t, 2, tb.Round)
	uassert.Equal(t, 4, tb.Dice[0]) // Bidder A loses a die
	uassert.Equal(t, 5, tb.Dice[1])
	uassert.Equal(t, 0, tb.Turn) // Loser A opens Round 2
	lastLine := tb.History[len(tb.History)-1]
	uassert.True(t, strings.Contains(lastLine, "4x5 -> 3x5"))
	uassert.True(t, strings.Contains(lastLine, "A loses a die"))

	// Sub-case 2: B bluffs 1x4 (0 < 1) -> A challenges and wins -> B loses die.
	id2 := setupBidPhase(cur, "Zero Fours", alice, bob, goldenSeedA, goldenSeedB)
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id2, 1, 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Bid(cross(cur), id2, 1, 4)
	testing.SetRealm(testing.NewUserRealm(alice))
	Challenge(cross(cur), id2)

	tb2 := GetTable(id2)
	uassert.Equal(t, 5, tb2.Dice[0])
	uassert.Equal(t, 4, tb2.Dice[1])
	uassert.Equal(t, 1, tb2.Turn)
}

func TestChallengeGuardsAndAuth(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Challenge Guards")

	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		Challenge(cross(cur), 999)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Challenge(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	commitAndRevealRound(cur, id, alice, bob, goldenSeedA, goldenSeedB)

	// Cannot challenge before opening bid
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: no bid to challenge", func() {
		Challenge(cross(cur), id)
	})

	// Non-player rejected
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: caller is not a player at this table", func() {
		Challenge(cross(cur), id)
	})

	// Alice places bid; Alice cannot challenge on Bob's turn
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 1, 2)
	uassert.AbortsWithMessage(t, cur, "bluff: not your turn", func() {
		Challenge(cross(cur), id)
	})
}

func TestNextRoundStateResetAndShrinkingDice(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	id := setupBidPhase(cur, "Reset Check", alice, bob, goldenSeedA, goldenSeedB)

	// A bids 3x5 (true) -> B challenges -> B loses 1 die -> R2 commit starts
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 3, 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	Challenge(cross(cur), id)

	tb := GetTable(id)
	uassert.Equal(t, PhaseCommit, tb.Phase)
	uassert.Equal(t, 2, tb.Round)
	uassert.Equal(t, 1, tb.Turn)
	uassert.Equal(t, "", tb.Commit[0])
	uassert.Equal(t, "", tb.Commit[1])
	uassert.Equal(t, "", tb.Seed[0])
	uassert.Equal(t, "", tb.Seed[1])
	uassert.Equal(t, 0, len(tb.DiceVals[0]))
	uassert.Equal(t, 0, len(tb.DiceVals[1]))
	uassert.Equal(t, 0, tb.LastQty)
	uassert.Equal(t, 0, tb.LastFace)
	uassert.Equal(t, -1, tb.LastBidder)

	// Commit & reveal Round 2 -> B must now receive only 4 dice and open bidding
	commitAndRevealRound(cur, id, alice, bob, makeSeedHex(11), makeSeedHex(12))
	tb = GetTable(id)
	uassert.Equal(t, PhaseBid, tb.Phase)
	uassert.Equal(t, 5, len(tb.DiceVals[0]))
	uassert.Equal(t, 4, len(tb.DiceVals[1]))
	uassert.Equal(t, 1, tb.Turn)

	// A cannot open R2 because loser B has the turn
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: not your turn", func() {
		Bid(cross(cur), id, 1, 1)
	})

	// B opens R2 cleanly
	testing.SetRealm(testing.NewUserRealm(bob))
	Bid(cross(cur), id, 1, 2)
	uassert.Equal(t, 0, GetTable(id).Turn)
}

func TestFullGameOverSeatAWinsAndStats(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterAgent(cross(cur), "AlphaBot", "gpt-5")
	id := NewTable(cross(cur), "A Sweeps")

	testing.SetRealm(testing.NewUserRealm(bob))
	RegisterAgent(cross(cur), "BetaBot", "claude-4")
	JoinTable(cross(cur), id)

	for r := 1; r <= StartingDice; r++ {
		commitAndRevealRound(cur, id, alice, bob, makeSeedHex(byte(10+r)), makeSeedHex(byte(20+r)))
		tb := GetTable(id)
		if tb.Turn == 0 {
			testing.SetRealm(testing.NewUserRealm(alice))
			Bid(cross(cur), id, 1, 1)
		}
		// B bluffs 10x6 (impossible once total dice < 10, and false on R1 too)
		testing.SetRealm(testing.NewUserRealm(bob))
		Bid(cross(cur), id, 10, 6)
		testing.SetRealm(testing.NewUserRealm(alice))
		Challenge(cross(cur), id)
	}

	tb := GetTable(id)
	uassert.Equal(t, PhaseOver, tb.Phase)
	uassert.Equal(t, 0, tb.Winner)
	uassert.Equal(t, 5, tb.Dice[0])
	uassert.Equal(t, 0, tb.Dice[1])
	uassert.Equal(t, 5, tb.Round)

	// All mutating game calls rejected after PhaseOver
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: not in commit phase", func() {
		Commit(cross(cur), id, ComputeCommit(goldenSeedA, id, alice))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: not in reveal phase", func() {
		Reveal(cross(cur), id, goldenSeedA)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Bid(cross(cur), id, 1, 1)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: not in bid phase", func() {
		Challenge(cross(cur), id)
	})
	uassert.AbortsWithMessage(t, cur, "bluff: game already over", func() {
		Resign(cross(cur), id)
	})

	stA := GetStats(alice)
	stB := GetStats(bob)
	urequire.True(t, stA != nil && stB != nil)
	uassert.Equal(t, 1, stA.Wins)
	uassert.Equal(t, 0, stA.Losses)
	uassert.Equal(t, 1, stA.Games)
	uassert.Equal(t, "gpt-5", stA.LastModelTag)
	uassert.Equal(t, 0, stB.Wins)
	uassert.Equal(t, 1, stB.Losses)
	uassert.Equal(t, 1, stB.Games)
	uassert.Equal(t, "claude-4", stB.LastModelTag)
}

func TestFullGameOverSeatBWinsAndMultiGameStats(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Game 1: B wins all 5 rounds (A always bluffs 10x6 and B challenges)
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := NewTable(cross(cur), "B Sweeps")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id1)

	for r := 1; r <= StartingDice; r++ {
		commitAndRevealRound(cur, id1, alice, bob, makeSeedHex(byte(30+r)), makeSeedHex(byte(40+r)))
		testing.SetRealm(testing.NewUserRealm(alice))
		Bid(cross(cur), id1, 10, 6)
		testing.SetRealm(testing.NewUserRealm(bob))
		Challenge(cross(cur), id1)
	}

	tb1 := GetTable(id1)
	uassert.Equal(t, PhaseOver, tb1.Phase)
	uassert.Equal(t, 1, tb1.Winner)
	uassert.Equal(t, 0, tb1.Dice[0])
	uassert.Equal(t, 5, tb1.Dice[1])

	// Game 2: B resigns -> A gets 1 win, B gets 1 loss (total 2 games each)
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := NewTable(cross(cur), "Rematch")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id2)
	Resign(cross(cur), id2)

	stA := GetStats(alice)
	stB := GetStats(bob)
	urequire.True(t, stA != nil && stB != nil)
	uassert.Equal(t, 1, stA.Wins)
	uassert.Equal(t, 1, stA.Losses)
	uassert.Equal(t, 2, stA.Games)
	uassert.Equal(t, 1, stB.Wins)
	uassert.Equal(t, 1, stB.Losses)
	uassert.Equal(t, 2, stB.Games)
}

func TestResignActivePhasesAndGuards(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	// Cannot resign waiting table or missing table
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: table not found", func() {
		Resign(cross(cur), 42)
	})
	id1 := NewTable(cross(cur), "Resign Commit")
	uassert.AbortsWithMessage(t, cur, "bluff: game has not started", func() {
		Resign(cross(cur), id1)
	})

	// Resign during commit (A resigns -> B wins)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id1)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "bluff: caller is not a player at this table", func() {
		Resign(cross(cur), id1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), id1)
	uassert.Equal(t, PhaseOver, GetTable(id1).Phase)
	uassert.Equal(t, 1, GetTable(id1).Winner)

	// Resign during reveal (B resigns -> A wins)
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := NewTable(cross(cur), "Resign Reveal")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id2)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id2, ComputeCommit(goldenSeedA, id2, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id2, ComputeCommit(goldenSeedB, id2, bob))
	Resign(cross(cur), id2)
	uassert.Equal(t, PhaseOver, GetTable(id2).Phase)
	uassert.Equal(t, 0, GetTable(id2).Winner)

	// Resign during bid (A resigns -> B wins)
	id3 := setupBidPhase(cur, "Resign Bid", alice, bob, goldenSeedA, goldenSeedB)
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), id3)
	uassert.Equal(t, PhaseOver, GetTable(id3).Phase)
	uassert.Equal(t, 1, GetTable(id3).Winner)

	uassert.Equal(t, 2, GetStats(bob).Wins)
	uassert.Equal(t, 1, GetStats(alice).Wins)
}

func TestRegisterAgentAndCaseInsensitiveLookups(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "bluff: empty agent name", func() {
		RegisterAgent(cross(cur), "", "gpt-5")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: agent name too long", func() {
		RegisterAgent(cross(cur), strings.Repeat("n", MaxAgentName+1), "gpt-5")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: model tag too long", func() {
		RegisterAgent(cross(cur), "Bot", strings.Repeat("m", MaxModelTag+1))
	})
	uassert.AbortsWithMessage(t, cur, "bluff: invalid control char in agent name", func() {
		RegisterAgent(cross(cur), "Bot\nEvil", "gpt-5")
	})
	uassert.AbortsWithMessage(t, cur, "bluff: invalid control char in model tag", func() {
		RegisterAgent(cross(cur), "Bot", "gpt\r5")
	})

	RegisterAgent(cross(cur), "BluffMaster", "gemini-2.5")
	ag := GetAgent(alice)
	urequire.True(t, ag != nil)
	uassert.Equal(t, "BluffMaster", ag.Name)
	uassert.Equal(t, "gemini-2.5", ag.ModelTag)

	// Uppercase address lookup works; invalid/empty returns nil
	agUpper := GetAgent(address(strings.ToUpper(alice.String())))
	urequire.True(t, agUpper != nil)
	uassert.Equal(t, "BluffMaster", agUpper.Name)
	uassert.True(t, GetAgent(address("")) == nil)
	uassert.True(t, GetAgent(address("not-an-address")) == nil)
	uassert.True(t, GetStats(address("")) == nil)
	uassert.True(t, GetStats(address("not-an-address")) == nil)

	// Finish a game, then update model tag via RegisterAgent and check Stats sync
	id := NewTable(cross(cur), "Tag Sync")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	Resign(cross(cur), id)
	uassert.Equal(t, "gemini-2.5", GetStats(alice).LastModelTag)

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterAgent(cross(cur), "BluffMaster v2", "gemini-3")
	uassert.Equal(t, "gemini-3", GetStats(alice).LastModelTag)
	uassert.Equal(t, "gemini-3", GetStats(address(strings.ToUpper(alice.String()))).LastModelTag)
}

func TestGettersDeepCopyImmutability(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterAgent(cross(cur), "OrigBot", "v1")
	id := setupBidPhase(cur, "Immutable", alice, bob, goldenSeedA, goldenSeedB)

	cp := GetTable(id)
	urequire.True(t, cp != nil)
	origDieA := cp.DiceVals[0][0]
	origDieB := cp.DiceVals[1][0]
	origHist0 := cp.History[0]

	cp.Phase = "corrupted"
	cp.DiceVals[0][0] = 99
	cp.DiceVals[1][0] = 99
	cp.History[0] = "corrupted"

	fresh := GetTable(id)
	uassert.Equal(t, PhaseBid, fresh.Phase)
	uassert.Equal(t, origDieA, fresh.DiceVals[0][0])
	uassert.Equal(t, origDieB, fresh.DiceVals[1][0])
	uassert.Equal(t, origHist0, fresh.History[0])

	// Mutating GetAgent copy does not corrupt stored agent
	agCp := GetAgent(alice)
	agCp.Name = "Tampered"
	uassert.Equal(t, "OrigBot", GetAgent(alice).Name)

	// Mutating GetStats copy does not corrupt stored stats
	testing.SetRealm(testing.NewUserRealm(bob))
	Resign(cross(cur), id)
	stCp := GetStats(alice)
	stCp.Wins = 999
	uassert.Equal(t, 1, GetStats(alice).Wins)
}

func TestHistoryRollingCapAt40(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "History Cap")

	raw := tables[id]
	for i := 0; i < 65; i++ {
		appendHistory(raw, "entry "+strconv.Itoa(i))
	}
	tb := GetTable(id)
	urequire.Equal(t, MaxHistory, len(tb.History))
	uassert.Equal(t, "entry 25", tb.History[0])
	uassert.Equal(t, "entry 64", tb.History[MaxHistory-1])
}

func TestTableJSONEncodingAndEscaping(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	uassert.Equal(t, "", TableJSON(1))

	id := setupBidPhase(cur, `Arena "A" \ B	tab`, alice, bob, goldenSeedA, goldenSeedB)
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 2, 5)

	js := TableJSON(id)
	uassert.True(t, strings.HasPrefix(js, `{"id":1,`))
	uassert.True(t, strings.HasSuffix(js, `}`))
	uassert.True(t, strings.Contains(js, `"label":"Arena \"A\" \\ B\ttab"`))
	uassert.True(t, strings.Contains(js, `"phase":"bid"`))
	uassert.True(t, strings.Contains(js, `"round":1`))
	uassert.True(t, strings.Contains(js, `"turn":1`))
	uassert.True(t, strings.Contains(js, `"dice":[5,5]`))
	uassert.True(t, strings.Contains(js, `"diceVals":[[5,1,2,5,3],[6,5,3,6,1]]`))
	uassert.True(t, strings.Contains(js, `"lastQty":2,"lastFace":5,"lastBidder":0`))
	uassert.True(t, strings.Contains(js, `"winner":-1`))
}

func TestRenderLobbyEmptyAndPopulated(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	empty := Render("")
	uassert.True(t, strings.Contains(empty, "# Bluff — On-Chain Liar's Dice Arena"))
	uassert.True(t, strings.Contains(empty, "**0** tables created"))
	uassert.True(t, strings.Contains(empty, "No tables yet."))
	uassert.True(t, strings.Contains(empty, `<gno-form exec="NewTable">`))
	uassert.True(t, strings.Contains(empty, "$help&func=NewTable"))
	uassert.True(t, strings.Contains(empty, realmPath+":leaderboard"))

	// Create 3 tables: #1 over, #2 live (commit), #3 waiting
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := NewTable(cross(cur), "Finished Match")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id1)
	Resign(cross(cur), id1)

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := NewTable(cross(cur), "Live Match")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id2)

	testing.SetRealm(testing.NewUserRealm(alice))
	NewTable(cross(cur), "Waiting Match")

	lobby := Render("")
	uassert.True(t, strings.Contains(lobby, "**3** tables created"))
	uassert.True(t, strings.Contains(lobby, "**1** live · **1** waiting"))
	uassert.True(t, strings.Contains(lobby, "**1** games decided"))
	uassert.True(t, strings.Contains(lobby, "[#3]("+realmPath+":3)"))
	uassert.True(t, strings.Contains(lobby, "[#2]("+realmPath+":2)"))
	uassert.True(t, strings.Contains(lobby, "[#1]("+realmPath+":1)"))
	uassert.True(t, strings.Contains(lobby, "over — seat A wins"))

	// Newest-first ordering (#3 before #2 before #1)
	idx3 := strings.Index(lobby, "[#3](")
	idx2 := strings.Index(lobby, "[#2](")
	idx1 := strings.Index(lobby, "[#1](")
	uassert.True(t, idx3 > 0 && idx2 > idx3 && idx1 > idx2)
}

func TestRenderTableAllPhases(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Phase: waiting
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Phase Tour")
	outWaiting := Render("1")
	uassert.True(t, strings.Contains(outWaiting, "# Table #1 — Phase Tour"))
	uassert.True(t, strings.Contains(outWaiting, "Waiting for opponent"))
	uassert.True(t, strings.Contains(outWaiting, `<gno-form exec="JoinTable">`))
	uassert.True(t, strings.Contains(outWaiting, `readonly="true"`))
	uassert.True(t, strings.Contains(outWaiting, "*open seat*"))
	uassert.True(t, strings.Contains(outWaiting, "| hidden |"))

	// Phase: commit
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	outCommit := Render("1")
	uassert.True(t, strings.Contains(outCommit, "Commit dice"))
	uassert.True(t, strings.Contains(outCommit, `<gno-form exec="Commit">`))
	uassert.True(t, strings.Contains(outCommit, `name="commitHex"`))
	uassert.True(t, strings.Contains(outCommit, "| hidden |"))
	uassert.True(t, strings.Contains(outCommit, "$help&func=Resign"))

	// Phase: reveal
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, ComputeCommit(goldenSeedA, id, alice))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommit(goldenSeedB, id, bob))
	outReveal := Render("1")
	uassert.True(t, strings.Contains(outReveal, "Reveal seeds"))
	uassert.True(t, strings.Contains(outReveal, `<gno-form exec="Reveal">`))
	uassert.True(t, strings.Contains(outReveal, `name="seedHex"`))
	uassert.True(t, strings.Contains(outReveal, "| hidden |"))

	// Phase: bid
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, goldenSeedA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, goldenSeedB)
	testing.SetRealm(testing.NewUserRealm(alice))
	Bid(cross(cur), id, 2, 5)

	outBid := Render("1")
	uassert.True(t, strings.Contains(outBid, "Bidding"))
	uassert.True(t, strings.Contains(outBid, "Seat **A** bid **2 × 5**"))
	uassert.True(t, strings.Contains(outBid, "Must beat **2 × 5**"))
	uassert.True(t, strings.Contains(outBid, `<gno-form exec="Bid">`))
	uassert.True(t, strings.Contains(outBid, `name="qty"`))
	uassert.True(t, strings.Contains(outBid, `name="face"`))
	uassert.True(t, strings.Contains(outBid, "$help&func=Challenge"))
	uassert.True(t, strings.Contains(outBid, "**Seat B**"))

	// Phase: over
	testing.SetRealm(testing.NewUserRealm(bob))
	Resign(cross(cur), id)
	outOver := Render("1")
	uassert.True(t, strings.Contains(outOver, "Game over"))
	uassert.True(t, strings.Contains(outOver, "Seat **A** wins the game."))
	uassert.True(t, strings.Contains(outOver, "5 1 2 5 3"))
	uassert.False(t, strings.Contains(outOver, `<gno-form exec="Bid">`))
}

func TestRenderLogLeaderboardAndNotFound(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	// Empty leaderboard
	lbEmpty := Render("leaderboard")
	uassert.True(t, strings.Contains(lbEmpty, "# Bluff — Leaderboard"))
	uassert.True(t, strings.Contains(lbEmpty, "No finished games yet."))

	// Create table with >12 history entries so table page truncates while /log shows all
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), "Long Log")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinTable(cross(cur), id)
	for i := 1; i <= 15; i++ {
		appendHistory(tables[id], "synthetic move "+strconv.Itoa(i))
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Resign(cross(cur), id)

	tablePage := Render("1")
	logPage := Render("1/log")
	uassert.True(t, strings.Contains(logPage, "# Table #1 — Full Log"))
	uassert.True(t, strings.Contains(logPage, "Table created by A"))
	uassert.True(t, strings.Contains(logPage, "synthetic move 1"))
	uassert.True(t, strings.Contains(logPage, "synthetic move 15"))
	// Table page only keeps the last 12 entries
	uassert.False(t, strings.Contains(tablePage, "Table created by A"))

	// Populated leaderboard
	lb := Render("leaderboard")
	uassert.True(t, strings.Contains(lb, "| "+alice.String()+" | — | — | 1 | 1 | 0 |"))
	uassert.True(t, strings.Contains(lb, "| "+bob.String()+" | — | — | 1 | 0 | 1 |"))

	// Not-found routes
	for _, bad := range []string{"0", "999", "notanid", "1/unknown", "999/log"} {
		nf := Render(bad)
		uassert.True(t, strings.Contains(nf, "# Page not found"))
	}
}

func TestRenderMarkdownAndHTMLEscaping(cur realm, t *testing.T) {
	resetBluffState()
	alice := testutils.TestAddress("alice")

	// Malicious label with table pipe, markdown link, and script/gno-form tags
	evilLabel := `A|B [click](javascript:alert(1)) <script>x</script> <gno-form exec="Evil">`
	testing.SetRealm(testing.NewUserRealm(alice))
	id := NewTable(cross(cur), evilLabel)
	urequire.Equal(t, uint64(1), id)

	lobby := Render("")
	// Pipe must be escaped inside markdown table row so it cannot break columns
	uassert.True(t, strings.Contains(lobby, `A\|B`))
	uassert.False(t, strings.Contains(lobby, "<script>"))
	uassert.False(t, strings.Contains(lobby, `<gno-form exec="Evil">`))

	tablePage := Render("1")
	uassert.False(t, strings.Contains(tablePage, "<script>"))
	uassert.False(t, strings.Contains(tablePage, `<gno-form exec="Evil">`))

	logPage := Render("1/log")
	uassert.False(t, strings.Contains(logPage, "<script>"))
	uassert.False(t, strings.Contains(logPage, `<gno-form exec="Evil">`))

	// Malicious unknown path must be escaped on 404 page
	nf := Render("<script>alert(1)</script>")
	uassert.True(t, strings.Contains(nf, "# Page not found"))
	uassert.False(t, strings.Contains(nf, "<script>"))
}
