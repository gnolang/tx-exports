package orgen

import (
	"chain"
	"strconv"
	"strings"
	"testing"
	"time"

	dice "gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/dice/v0"
	"gno.land/p/g1xs8g4c2fv0k5ypkhukx6k5fqs82akgp7v7pacv/roundvote/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

const (
	alice   address = "g1v9kxjcm9qqqqqqqqqqqqqqqqqqqqqqqqhkkcn4"
	bob     address = "g1vfhkyqqqqqqqqqqqqqqqqqqqqqqqqqqq99j5a8"
	carol   address = "g1vdshymmvqqqqqqqqqqqqqqqqqqqqqqqqlxn47h"
	dave    address = "g1v3shvegqqqqqqqqqqqqqqqqqqqqqqqqqhnee6f"
	mallory address = "g1d4skcmr0wfusqqqqqqqqqqqqqqqqqqqquyelr2"

	blocksPerHour = 720 // testing.SkipHeights moves time 5 s per block
	blocksPerDay  = 17280
)

// reset puts the realm back to a fresh deploy at the current test time.
func reset() {
	paused = false
	roundLength = DefaultRoundLength
	hero = nil
	runID = 0
	runs = avl.NewTree()
	roundID = 0
	round = nil
	roundEnc = 0
	rounds = avl.NewTree()
	chronicle = avl.NewTree()
	encounters = avl.NewTree()
	encSeq = 0
	bandDeck = [][]int{{}, {}, {}}
	hands = avl.NewTree()
	totalVotes, deepestDepth, forgedMet, forgeProposals = 0, 0, 0, 0
	deepestHero = ""
	dayHands, dayReturning, prevDayHands, omen = 0, 0, 0, 0
	omenDays = avl.NewTree()
	proposalSeq = 0
	forgedToday, forgeDay = 0, 0
	waiting = [][]*Proposal{{}, {}, {}}
	forgeLog = avl.NewTree()
	recentVoters = avl.NewTree()
	quorumIn = 0
	recentEnc = nil
	setup(time.Now().Unix())
	// Most tests play rounds that run on their clock; the instant-roll
	// tests turn the quorum back on with expectQuorum.
	quorumOff = true
}

// expectQuorum makes the given hands the last round's voters, so the
// current round rolls as soon as all of them have voted. It also moves the
// round's opening back past the grace period.
func expectQuorum(addrs ...address) {
	quorumOff = false
	quorumIn = 0
	recentVoters = avl.NewTree()
	for _, a := range addrs {
		recentVoters.Set(a.String(), roundID-1)
	}
	roundOpened = time.Now().Unix() - QuorumGrace
}

// afterGrace moves time past the current round's grace period.
func afterGrace() { testing.SkipHeights(QuorumGrace/5 + 1) }

// force replaces the current round's encounter with the one titled title.
func force(t *testing.T, title string) *Encounter {
	t.Helper()
	var found *Encounter
	encounters.Iterate("", "", func(_ string, v any) bool {
		e := v.(*Encounter)
		if e.Title == title {
			found = e
			return true
		}
		return false
	})
	urequire.True(t, found != nil, "no encounter "+title)
	now := time.Now().Unix()
	roundEnc = found.ID
	round = roundvote.MustNew(len(found.Choices), now, now+idleWindow)
	rounds.Set(pad(roundID), round)
	return found
}

// Note: testing.SetRealm applies to the frame that calls it, so tests call
// it inline rather than through a helper.

// ── Voting rules ─────────────────────────────────────────────────────────

func TestOneVotePerAddress(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	uassert.AbortsWithMessage(t, cur, "orgen: you already voted this round", func() {
		Vote(cross(cur), 1, 1)
	})
	uassert.Equal(t, 1, round.Total())
	uassert.Equal(t, 1, totalVotes)
}

func TestVoteRejectsStaleRoundAndBadChoice(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "orgen: round 7 hasn't opened yet; the current round is 1", func() {
		Vote(cross(cur), 7, 0)
	})
	uassert.AbortsContains(t, cur, "orgen: choice must be between 0 and", func() {
		Vote(cross(cur), 1, 9)
	})
	uassert.AbortsContains(t, cur, "orgen: choice must be between 0 and", func() {
		Vote(cross(cur), 1, -1)
	})
	uassert.Equal(t, 0, round.Total())
}

func TestContractsAndScriptsCannotPlay(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/mallory/sockpuppets"))
	uassert.AbortsWithMessage(t, cur, errNotUserCall, func() { Vote(cross(cur), 1, 0) })
	uassert.AbortsWithMessage(t, cur, errNotUserCall, func() { Advance(cross(cur)) })
	uassert.AbortsWithMessage(t, cur, errNotUserCall, func() { Forge(cross(cur), 0, 0, 0, 0) })
	// A maketx run script has a package path too (gno.land/e/<addr>/run), so
	// IsUserCall refuses it for the same reason: it could roll, peek and
	// revert. The test harness cannot build that realm kind directly.
	uassert.Equal(t, 0, round.Total())
}

func TestPausedHouse(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	SetPaused(cross(cur), true)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, errPaused, func() { Vote(cross(cur), 1, 0) })
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	SetPaused(cross(cur), false)
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	uassert.Equal(t, 1, round.Total())
}

// ── Keeper powers ────────────────────────────────────────────────────────

func TestOnlyKeeperAdministers(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { SetRoundLength(cross(cur), 60) })
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { SetPaused(cross(cur), true) })
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { AddEncounter(cross(cur), 0, 0, 0, 0) })
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { TransferOwnership(cross(cur), mallory) })

	testing.SetRealm(testing.NewUserRealm(ownerAddr))
	uassert.AbortsContains(t, cur, "between 60 and 86400", func() { SetRoundLength(cross(cur), 59) })
	SetRoundLength(cross(cur), 600)
	uassert.Equal(t, int64(600), roundLength)
	// Round 1 has no votes yet, so its clock has not started.
	uassert.False(t, clockStarted())
	before := encounters.Size()
	AddEncounter(cross(cur), 8, 1, 3, 2)
	uassert.Equal(t, before+1, encounters.Size())

	TransferOwnership(cross(cur), alice)
	uassert.True(t, owner.OwnedBy(alice))
	uassert.AbortsWithMessage(t, cur, errNotOwner, func() { SetRoundLength(cross(cur), 600) })
}

// ── Resolution ───────────────────────────────────────────────────────────

func TestMostVotedChoiceIsPlayed(cur realm, t *testing.T) {
	reset()
	force(t, "The Rat King's Toll")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0) // Pay 3 gold: no roll
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 0)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 1)

	testing.SkipHeights(blocksPerHour + 1)
	testing.SetRealm(testing.NewUserRealm(dave))
	Advance(cross(cur))

	e := getEntry(1)
	urequire.True(t, e != nil, "round 1 was not recorded")
	uassert.Equal(t, 0, e.Choice)
	uassert.Equal(t, 3, e.Hands)
	uassert.Equal(t, 2, hero.Gold) // 5 - 3
	uassert.Equal(t, 1, hero.Depth)
	uassert.Equal(t, 2, roundID)
	uassert.True(t, round.Open(time.Now().Unix()))
	uassert.True(t, strings.Contains(Render(""), "The Lantern House chose **Pay 3 gold** (2 of 3 hands)"))
}

func TestEmptyRoundWaitsForTheFirstVote(cur realm, t *testing.T) {
	reset()
	// Ten idle days: nothing expires, so the first visitor finds an open round.
	testing.SkipHeights(10 * blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	Advance(cross(cur))
	uassert.Equal(t, 0, chronicle.Size())
	uassert.Equal(t, 1, roundID)
	uassert.True(t, round.Open(time.Now().Unix()))
	uassert.True(t, strings.Contains(Render(""), "The clock starts at the first vote"))
	uassert.True(t, strings.Contains(Render(""), "[**Vote**]("))
	uassert.True(t, strings.Contains(AgentBrief(), "status=open clock=starts_at_first_vote"))

	// The first vote starts the round's clock.
	Vote(cross(cur), 1, 0)
	uassert.True(t, clockStarted())
	uassert.Equal(t, time.Now().Unix()+roundLength, round.Deadline())
	uassert.True(t, strings.Contains(AgentBrief(), "status=open closes_in="))
}

func TestLateVoteRollsTheDiceAndTheRollStands(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SkipHeights(blocksPerHour + 1)

	// Bob loaded the page before the deadline and votes late. His call rolls
	// round 1 and returns without panicking, so the roll is kept. His vote
	// is not counted anywhere.
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 0)
	uassert.Equal(t, 1, chronicle.Size())
	uassert.Equal(t, 2, roundID)
	uassert.Equal(t, 0, round.Total())
	uassert.Equal(t, 1, totalVotes)
	uassert.Equal(t, 1, getEntry(1).Hands)

	// A vote for a round that closed earlier changes nothing and is refused.
	uassert.AbortsWithMessage(t, cur, "orgen: round 1 has already rolled; reload the page and vote in round 2", func() {
		Vote(cross(cur), 1, 0)
	})
	// With the current round number the vote counts.
	Vote(cross(cur), 2, 0)
	uassert.Equal(t, 1, round.Total())
}

func TestFirstVoteOnAFreshGameRollsAtOnce(cur realm, t *testing.T) {
	reset()
	expectQuorum() // a fresh deploy: nobody voted last round
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.True(t, strings.Contains(Render(""), "The first vote rolls the dice at once"))
	Vote(cross(cur), 1, 0)
	e := getEntry(1)
	urequire.True(t, e != nil, "round 1 did not roll")
	uassert.True(t, e.Early)
	uassert.Equal(t, 2, roundID)
	uassert.False(t, clockStarted())

	// Playing alone, every vote rolls at once: alice is the whole quorum.
	afterGrace()
	Vote(cross(cur), 2, 0)
	uassert.Equal(t, 2, chronicle.Size())
	uassert.Equal(t, 3, roundID)
}

func TestQuorumRollsTheRoundEarly(cur realm, t *testing.T) {
	reset()
	expectQuorum(alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	// A newcomer's vote counts but does not complete the quorum.
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 1)
	uassert.Equal(t, 0, chronicle.Size())
	page := Render("")
	uassert.True(t, strings.Contains(page, "1 of 2 so far"))
	uassert.True(t, strings.Contains(page, "Waiting for [g1vfhkyq"))

	// Bob was the last hand from the round before: his vote rolls the dice.
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 0)
	e := getEntry(1)
	urequire.True(t, e != nil, "the quorum did not roll round 1")
	uassert.True(t, e.Early)
	uassert.Equal(t, 3, e.Hands)
	uassert.Equal(t, 0, e.Choice)

	// The three of them are the next round's quorum.
	uassert.Equal(t, 3, recentVoters.Size())
	uassert.Equal(t, 0, quorumIn)
}

func TestANewRoundGivesNewcomersAMoment(cur realm, t *testing.T) {
	reset()
	expectQuorum(alice, bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 0) // rolls round 1; round 2 opens now
	uassert.Equal(t, 2, roundID)

	// Alice and bob are fast: their votes complete the quorum inside the
	// grace period, so the round stays open for a newcomer.
	Vote(cross(cur), 2, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 2, 0)
	uassert.Equal(t, 2, roundID)
	uassert.True(t, strings.Contains(Render(""), "Everyone is in"))
	uassert.AbortsContains(t, cur, "roll the dice from", func() { Advance(cross(cur)) })
	uassert.Equal(t, 2, roundID)

	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 2, 1)
	uassert.Equal(t, 2, roundID)

	// Once the grace period is over, anyone can roll it.
	afterGrace()
	Advance(cross(cur))
	uassert.Equal(t, 3, roundID)
	uassert.Equal(t, 3, getEntry(2).Hands)
}

func TestALonePlayerNeverWaits(cur realm, t *testing.T) {
	reset()
	expectQuorum(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	for n := 1; n <= 3; n++ {
		hero.HP = MaxHP
		Vote(cross(cur), n, 0) // no time passes: each vote still rolls
		uassert.Equal(t, n+1, roundID)
	}
}

func TestTheQuorumWaitsForHandsFromTheLastTwoRounds(cur realm, t *testing.T) {
	reset()
	expectQuorum()
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 0) // round 1: bob alone rolls it
	// Rounds 2 and 3: only alice plays. Bob voted in one of the last two
	// rounds, so each round waits for him and runs on its clock.
	for n := 2; n <= 3; n++ {
		afterGrace()
		testing.SetRealm(testing.NewUserRealm(alice))
		Vote(cross(cur), n, 0)
		uassert.Equal(t, n, roundID)
		testing.SkipHeights(blocksPerHour + 1)
		Advance(cross(cur))
	}
	// Bob hasn't voted in the last two rounds, so round 4 no longer waits
	// for him: alice's vote rolls it at once.
	uassert.False(t, recentVoters.Has(bob.String()))
	Vote(cross(cur), 4, 0)
	uassert.Equal(t, 5, roundID)
	uassert.True(t, getEntry(4).Early)
}

func TestAPriceTheHeroCantPayDoesNothing(cur realm, t *testing.T) {
	reset()
	force(t, "The Rat King's Toll")
	hero.Gold = 2
	depth := hero.Depth
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.True(t, strings.Contains(Render(""), "can't pay"))
	uassert.True(t, strings.Contains(AgentBrief(), "cant_pay"))
	Vote(cross(cur), 1, 0) // Pay 3 gold
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 1) // Fight: bob calls it if the fight would have worked
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 0)
	testing.SkipHeights(blocksPerHour + 1)
	Advance(cross(cur))

	e := getEntry(1)
	uassert.False(t, e.Success)
	uassert.True(t, strings.Contains(e.Outcome, "Nothing happens"))
	uassert.Equal(t, 2, hero.Gold)
	uassert.Equal(t, depth, hero.Depth)
	uassert.True(t, e.Roads()[0].Short)
	if e.Roads()[1].Success {
		uassert.Equal(t, 1, getHand(bob).CalledIt)
	}

	// With the gold, the same price works.
	hero.Gold = 3
	uassert.True(t, canPay(mustEncounter(e.Encounter).Choices[0], hero.Gold, 0))
}

func TestChancesAreExact(t *testing.T) {
	uassert.Equal(t, 58, chancePercent("2d6", 0, 7))
	uassert.Equal(t, 72, chancePercent("2d6", 1, 7))
	uassert.Equal(t, 50, chancePercent("1d6", 0, 4))
	uassert.Equal(t, 100, chancePercent("2d6", 0, 2))
	uassert.Equal(t, 0, chancePercent("2d6", 0, 13))
}

func TestTheDrawSkipsRecentCards(cur realm, t *testing.T) {
	reset()
	expectQuorum()
	testing.SetRealm(testing.NewUserRealm(alice))
	seen := []int{roundEnc}
	for n := 1; n <= 12; n++ {
		hero.HP = MaxHP // keep the hero alive and in the Shallows
		hero.Depth = 0
		afterGrace()
		Vote(cross(cur), n, 0)
		seen = append(seen, roundEnc)
	}
	for i := 1; i < len(seen); i++ {
		for j := i - recentEncMax; j < i; j++ {
			if j >= 0 && seen[j] == seen[i] {
				t.Errorf("encounter %d came back after %d rounds", seen[i], i-j)
			}
		}
	}
}

func TestBigRoundsFallBackToTheClock(cur realm, t *testing.T) {
	reset()
	expectQuorum()
	now := time.Now().Unix()
	startClock(now)
	for i := 0; i <= QuorumCap; i++ {
		voter := chain.PackageAddress("gno.land/r/test/hand" + strconv.Itoa(i))
		urequire.NoError(t, round.Vote(voter, 0, now))
	}
	rememberVoters()
	uassert.True(t, quorumOff)
	uassert.Equal(t, 0, recentVoters.Size())
	uassert.False(t, quorumMet())
	uassert.True(t, strings.Contains(quorumText(), "when the clock runs out"))
}

func TestTieIsBrokenByADie(cur realm, t *testing.T) {
	reset()
	force(t, "The Cellar Door")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 2)
	testing.SkipHeights(blocksPerHour + 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	Advance(cross(cur))
	e := getEntry(1)
	uassert.Equal(t, 2, e.TieSides)
	uassert.True(t, e.TieFace == 1 || e.TieFace == 2)
	want := []int{0, 2}[e.TieFace-1]
	uassert.Equal(t, want, e.Choice)
}

func TestRollsCanBeRecomputed(cur realm, t *testing.T) {
	reset()
	force(t, "The Cellar Door")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0) // Kick it open: 2d6 vs 7
	testing.SkipHeights(blocksPerHour + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Advance(cross(cur))
	e := getEntry(1)
	urequire.Equal(t, "2d6", e.Notation)

	// Anyone can rebuild the roll from the published seed input.
	seed := dice.Seed(e.SeedInput)
	uassert.Equal(t, e.Seed, dice.Hex(seed))
	res, err := dice.Roll(dice.Sub(seed, "check"), "2d6")
	urequire.NoError(t, err)
	uassert.Equal(t, joinInts(res.Faces, ","), joinInts(e.Faces, ","))
	uassert.Equal(t, res.Total+e.Bonus+e.Luck, e.Total)
	uassert.Equal(t, e.Total >= 7, e.Success)

	page := Render("verify/1")
	uassert.True(t, strings.Contains(page, e.SeedInput))
	uassert.True(t, strings.Contains(page, "It should print `["+joinInts(e.Faces, ", ")+"]`"))
}

func TestDeathArchivesTheRunAndANewHeroRises(cur realm, t *testing.T) {
	reset()
	first := hero.Name
	hero.HP = 2
	hero.Items = []int{itemOakShield, itemEmberAxe}
	force(t, "The Mirror Hero")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 2) // Look away: -2 HP, no roll
	testing.SetRealm(testing.NewUserRealm(dave))
	Vote(cross(cur), 1, 2)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 0) // outvoted
	testing.SkipHeights(blocksPerHour + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Advance(cross(cur))

	e := getEntry(1)
	uassert.True(t, e.Died)
	uassert.Equal(t, 2, runID)
	uassert.Equal(t, MaxHP, hero.HP)
	uassert.Equal(t, e.NextHero, hero.Name)
	// The newest item goes to the next hero.
	uassert.Equal(t, 1, len(hero.Items))
	uassert.Equal(t, itemEmberAxe, hero.Items[0])
	uassert.Equal(t, first, hero.HeirOf)
	uassert.True(t, strings.Contains(Render(""), "carries the Ember Axe, left by"))

	r := getRun(1)
	uassert.False(t, r.Alive)
	uassert.Equal(t, first, r.Hero)
	uassert.Equal(t, "The Mirror Hero", r.Cause)
	uassert.Equal(t, 3, r.voters.Size())

	stone := Render("fallen/1")
	uassert.True(t, strings.Contains(stone, "They warned against it:"))
	uassert.True(t, strings.Contains(stone, "hand/"+carol.String()+") ("))
	uassert.True(t, strings.Contains(stone, "# Here lies "+first))
	uassert.True(t, strings.Contains(stone, "They left the Ember Axe to the next hero."))
	uassert.True(t, strings.Contains(stone, "hand/"+alice.String()))
	uassert.True(t, strings.Contains(Render("fallen"), first))
	uassert.True(t, strings.Contains(Render(""), "has fallen"))

	// The new hero's run starts counting hands afresh.
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 2, 0)
	uassert.Equal(t, 2, getHand(carol).Runs)
	uassert.Equal(t, 1, getHand(alice).Runs)
}

func TestCatchUpIsBounded(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	// Ten idle days after a vote: one call resolves exactly one round, and the
	// next round waits for its first vote, so gas stays flat.
	testing.SkipHeights(10 * blocksPerDay)
	Advance(cross(cur))
	uassert.Equal(t, 1, chronicle.Size())
	uassert.Equal(t, 2, roundID)
	Advance(cross(cur)) // nothing more to do
	uassert.Equal(t, 1, chronicle.Size())
}

// ── The roads not taken ──────────────────────────────────────────────────

func TestEveryRoadGetsTheSameThrow(cur realm, t *testing.T) {
	reset()
	enc := force(t, "The Cellar Door")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 0)
	testing.SkipHeights(blocksPerHour + 1)
	Advance(cross(cur))

	e := getEntry(1)
	urequire.Equal(t, len(enc.Choices), len(e.Roads()))
	// The road taken is the roll that was applied.
	uassert.Equal(t, e.Total, e.Roads()[e.Choice].Total)
	uassert.Equal(t, e.Success, e.Roads()[e.Choice].Success)
	// Every road is checked against the same throw and can be recomputed.
	check := dice.Sub(dice.Seed(e.SeedInput), "check")
	for i, c := range enc.Choices {
		r := e.Roads()[i]
		if c.Dice == "" {
			uassert.False(t, r.Checked)
			uassert.True(t, r.Success)
			continue
		}
		res, err := dice.Roll(check, c.Dice)
		urequire.NoError(t, err)
		uassert.Equal(t, joinInts(res.Faces, ","), joinInts(r.Faces, ","))
		uassert.Equal(t, r.Total >= c.DC, r.Success)
	}
	uassert.True(t, strings.Contains(Render("round/1"), "The roads not taken"))
	uassert.True(t, strings.Contains(Render(""), "The roads not taken"))
}

func TestCallersWhoseRoadWouldHaveWorkedGetForesight(cur realm, t *testing.T) {
	reset()
	force(t, "The Cellar Door")
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 1, 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 1)

	// The House took road 1 and it failed; road 0 would have worked.
	roads := []Road{{Checked: true, Total: 9, DC: 7, Success: true}, {Checked: true, Total: 5, DC: 8}}
	uassert.Equal(t, 1, creditCallers(1, roads))
	uassert.Equal(t, 1, getHand(alice).CalledIt)
	uassert.Equal(t, 0, getHand(bob).CalledIt)

	// A road with no roll counts when the hero could have paid for it, and
	// not when the hero couldn't.
	roads = []Road{{Success: true}, {Checked: true, Total: 5, DC: 8}}
	uassert.Equal(t, 1, creditCallers(1, roads))
	roads = []Road{{Short: true}, {Checked: true, Total: 5, DC: 8}}
	uassert.Equal(t, 0, creditCallers(1, roads))

	getHand(alice).CalledIt = 3
	uassert.Equal(t, "Seer", title(getHand(alice)))
	uassert.True(t, strings.Contains(Render("hand/"+alice.String()), "Called it | 3"))
}

func TestBonusesPackIntoOneNumber(t *testing.T) {
	for f := 0; f <= MaxItemBonus; f++ {
		for s := 0; s <= MaxItemBonus; s++ {
			for w := 0; w <= MaxItemBonus; w++ {
				p := f + 4*s + 16*w
				uassert.Equal(t, f, unpackBonus(p, KindFight))
				uassert.Equal(t, s, unpackBonus(p, KindSneak))
				uassert.Equal(t, w, unpackBonus(p, KindWits))
				uassert.Equal(t, 0, unpackBonus(p, KindLuck))
			}
		}
	}
}

// ── Items ────────────────────────────────────────────────────────────────

func TestInventoryAndBonuses(cur realm, t *testing.T) {
	reset()
	hero.Items = []int{}
	for _, it := range []int{itemRustySword, itemOakShield, itemEmberAxe, itemWarHorn, itemLantern, itemOldMap} {
		applyEffect(Effect{Item: it})
	}
	uassert.Equal(t, MaxItems, len(hero.Items))
	uassert.Equal(t, MaxItemBonus, itemBonus(KindFight)) // four fight items, capped at 3
	uassert.Equal(t, 2, itemBonus(KindWits))
	uassert.Equal(t, 0, itemBonus(KindLuck))

	gained, lost := applyEffect(Effect{Item: itemSoftBoots}) // full: oldest goes
	uassert.Equal(t, itemSoftBoots, gained)
	uassert.Equal(t, itemRustySword, lost)

	_, lost = applyEffect(Effect{LoseItem: true}) // the newest goes
	uassert.Equal(t, itemSoftBoots, lost)

	applyEffect(Effect{HP: -100, Gold: -100, Depth: -100})
	uassert.Equal(t, 0, hero.HP)
	uassert.Equal(t, 0, hero.Gold)
	uassert.Equal(t, 0, hero.Depth)
}

// ── The Omen ─────────────────────────────────────────────────────────────

func TestOmenThresholds(t *testing.T) {
	uassert.Equal(t, 0, omenFor(2, 2)) // too few hands for an omen
	uassert.Equal(t, 1, omenFor(2, 4))
	uassert.Equal(t, 0, omenFor(1, 4))
	uassert.Equal(t, -1, omenFor(0, 5))
	uassert.Equal(t, -1, omenFor(1, 6))
	uassert.Equal(t, 0, omenFor(2, 10))
}

func TestOmenFollowsReturningHands(cur realm, t *testing.T) {
	reset()
	setRoundLength(86400)

	// Day 1: four hands.
	for _, a := range []address{alice, bob, carol, dave} {
		testing.SetRealm(testing.NewUserRealm(a))
		Vote(cross(cur), roundID, 0)
	}
	testing.SkipHeights(blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	Advance(cross(cur))
	uassert.Equal(t, 0, omen) // no day before day 1

	// Day 2: three of the four come back.
	for _, a := range []address{alice, bob, carol} {
		testing.SetRealm(testing.NewUserRealm(a))
		Vote(cross(cur), roundID, 0)
	}
	uassert.Equal(t, 3, dayReturning)
	uassert.Equal(t, 2, getHand(alice).Streak)
	testing.SkipHeights(blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	Advance(cross(cur))
	uassert.Equal(t, 1, omen) // 3 of 4 came back: good omen
	uassert.True(t, strings.Contains(Render(""), "Good omen"))

	// Day 3: nobody plays. Day 4 is cursed.
	testing.SkipHeights(blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(alice))
	Advance(cross(cur))
	uassert.Equal(t, -1, omen)
	uassert.True(t, strings.Contains(Render(""), "Ill omen"))
	uassert.Equal(t, 0, liveStreak(getHand(alice)))
	uassert.True(t, omenDays.Size() >= 3)
}

func setRoundLength(s int64) {
	roundLength = s
	// Re-open the current round with the new length so the test can vote all day.
	now := time.Now().Unix()
	round = roundvote.MustNew(round.Choices(), now, now+s)
	rounds.Set(pad(roundID), round)
}

// ── The Forge ────────────────────────────────────────────────────────────

func TestForgeFlow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	deck := encounters.Size()
	Forge(cross(cur), 8, 0, itemEmberAxe, 1) // a Troll, shallows, axe, medium risk
	uassert.AbortsWithMessage(t, cur, "orgen: you already forged today; come back tomorrow", func() {
		Forge(cross(cur), 0, 0, 0, 0)
	})
	testing.SetRealm(testing.NewUserRealm(bob))
	Forge(cross(cur), 1, 0, 0, 0) // a Goblin, shallows

	// Both join the deck at once, with their forgers' names on them.
	uassert.Equal(t, deck+2, encounters.Size())
	troll := mustEncounter(encSeq - 1)
	uassert.Equal(t, "A Troll Bars the Way", troll.Title)
	uassert.Equal(t, alice.String(), troll.Forger.String())
	uassert.Equal(t, 2, len(waiting[BandShallow]))
	uassert.True(t, strings.Contains(Render("forge"), "A Troll Bars the Way"))
	uassert.True(t, strings.Contains(Render(""), "Next up:** A Troll Bars the Way"))

	// The next round in the shallows is the Troll, then the Goblin.
	testing.SetRealm(testing.NewUserRealm(carol))
	Vote(cross(cur), 1, 0)
	testing.SkipHeights(blocksPerHour + 1)
	Advance(cross(cur))
	// One round moves the hero at most one floor, so they are still in the
	// shallows.
	urequire.Equal(t, BandShallow, bandOf(hero.Depth))
	uassert.Equal(t, troll.ID, roundEnc)
	uassert.Equal(t, 1, getHand(alice).ForgeMet)
	uassert.Equal(t, 1, forgedMet)
	uassert.Equal(t, 1, len(waiting[BandShallow]))
	uassert.True(t, strings.Contains(Render("forge"), "met in [round 2]"))

	// A card forged for the deeps waits for the hero to get there.
	testing.SkipHeights(blocksPerDay)
	testing.SetRealm(testing.NewUserRealm(dave))
	Forge(cross(cur), 3, BandDeep, 0, 2)
	uassert.Equal(t, 1, len(waiting[BandDeep]))
}

func TestForgeValidationAndCap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "foe must be", func() { Forge(cross(cur), 12, 0, 0, 0) })
	uassert.AbortsContains(t, cur, "band must be", func() { Forge(cross(cur), 0, 3, 0, 0) })
	uassert.AbortsContains(t, cur, "reward must be", func() { Forge(cross(cur), 0, 0, 13, 0) })
	uassert.AbortsContains(t, cur, "risk must be", func() { Forge(cross(cur), 0, 0, 0, -1) })

	for i := 0; i < ForgeCapPerDay; i++ {
		testing.SetRealm(testing.NewUserRealm(forgeHands[i]))
		Forge(cross(cur), i%len(foes), 0, 0, 0)
	}
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsContains(t, cur, "the forge is full today", func() { Forge(cross(cur), 0, 0, 0, 0) })
}

func TestForgedCardsStayBalanced(t *testing.T) {
	for foe := range foes {
		for band := 0; band < 3; band++ {
			for risk := 0; risk < 3; risk++ {
				e := buildForged(foe, band, 0, risk, "", 0)
				fight := e.Choices[0]
				uassert.True(t, fight.DC >= 6 && fight.DC <= 14, "dc out of range")
				uassert.True(t, -fight.Lose.HP >= 1 && -fight.Lose.HP <= 10, "damage out of range")
				uassert.True(t, fight.Win.Gold <= 18, "gold out of range")
				uassert.Equal(t, 3, len(e.Choices))
			}
		}
	}
}

// ── Reading ──────────────────────────────────────────────────────────────

func TestGettersReturnCopies(cur realm, t *testing.T) {
	reset()
	hero.Items = []int{itemLantern}
	hv := CurrentHero()
	hv.Items[0] = "Stolen"
	uassert.Equal(t, "Lantern", CurrentHero().Items[0])

	rv := CurrentRound()
	rv.Choices[0].Votes = 999
	uassert.Equal(t, 0, CurrentRound().Choices[0].Votes)

	_, ok := GetRun(1)
	uassert.True(t, ok)
	_, ok = GetHand(alice)
	uassert.False(t, ok)

	brief := AgentBrief()
	uassert.True(t, strings.Contains(brief, "ORGEN round=1 status=open"))
	uassert.True(t, strings.Contains(brief, "Vote(roundNumber=1, choice=N)"))
}

func TestEveryPageRendersEvenWithHostileInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	paths := []string{
		"", "round/1", "round/2", "round/abc", "round/0", "round/-1", "round/9999999999999",
		"chronicle", "chronicle?page=2", "chronicle?page=x", "fallen", "fallen/1", "fallen/0", "fallen/x",
		"forge", "hand/" + alice.String(), "hand/" + bob.String(), "hand/notanaddress", "hand/<script>",
		"stats", "verify/1", "verify/x", "how", "agent", "../../etc", "nope/nope/nope",
	}
	for _, p := range paths {
		out := Render(p)
		uassert.True(t, len(out) > 0, "empty page for "+p)
		uassert.False(t, strings.Contains(out, "<script>"), "unescaped input on "+p)
	}
	uassert.True(t, strings.Contains(Render("nope/nope/nope"), "Lost in the dark"))
}

// forgeHands are twenty valid test addresses.
var forgeHands = []address{
	"g1dpskuepsxqqqqqqqqqqqqqqqqqqqqqqq6dy26z",
	"g1dpskuepsxyqqqqqqqqqqqqqqqqqqqqqq9ahvxz",
	"g1dpskuepsxgqqqqqqqqqqqqqqqqqqqqqqdytxtz",
	"g1dpskuepsxvqqqqqqqqqqqqqqqqqqqqqqj5cqhz",
	"g1dpskuepsxsqqqqqqqqqqqqqqqqqqqqqqal6j3z",
	"g1dpskuepsx5qqqqqqqqqqqqqqqqqqqqqqz0f5dz",
	"g1dpskuepsxcqqqqqqqqqqqqqqqqqqqqqq2k47qz",
	"g1dpskuepsxuqqqqqqqqqqqqqqqqqqqqqq4xxcuz",
	"g1dpskueps8qqqqqqqqqqqqqqqqqqqqqqqg5fvv7",
	"g1dpskueps8yqqqqqqqqqqqqqqqqqqqqqqhy62s7",
	"g1dpskuep3xqqqqqqqqqqqqqqqqqqqqqqq9yt8qu",
	"g1dpskuep3xyqqqqqqqqqqqqqqqqqqqqqq65cpuu",
	"g1dpskuep3xgqqqqqqqqqqqqqqqqqqqqqqjdyt3u",
	"g1dpskuep3xvqqqqqqqqqqqqqqqqqqqqqqdahddu",
	"g1dpskuep3xsqqqqqqqqqqqqqqqqqqqqqqzk4ltu",
	"g1dpskuep3x5qqqqqqqqqqqqqqqqqqqqqqaxxehu",
	"g1dpskuep3xcqqqqqqqqqqqqqqqqqqqqqq4l6n6u",
	"g1dpskuep3xuqqqqqqqqqqqqqqqqqqqqqq20f4xu",
	"g1dpskuep38qqqqqqqqqqqqqqqqqqqqqqqhaxpkq",
	"g1dpskuep38yqqqqqqqqqqqqqqqqqqqqqqgd482q",
}

func TestARepeatVoteAfterTheClockIsNotALateVote(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Vote(cross(cur), 1, 0)
	testing.SkipHeights(blocksPerHour + 1)
	Vote(cross(cur), 1, 0) // a double click after the clock: rolls the round
	uassert.Equal(t, 2, roundID)
	uassert.Equal(t, 0, getHand(alice).LateRound)
	uassert.False(t, strings.Contains(Render("hand/"+alice.String()), "came after the clock"))

	// Bob never voted in round 2: his vote after the clock is late.
	quorumOff = true // keep round 2 on its clock
	Vote(cross(cur), 2, 0)
	testing.SkipHeights(blocksPerHour + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	Vote(cross(cur), 2, 1)
	uassert.Equal(t, 2, getHand(bob).LateRound)
}
