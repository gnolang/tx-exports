package tavernbrawl

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	rules "gno.land/p/g163c3f80xdvfdxu6vzzx94hxrs42jesd4md8wnd/brawlrules/v0"
)

// NOTE: cross(cur) must be called in each test's own frame for
// testing.SetRealm to take effect, so setup is repeated in each test.

var (
	pkgAddr = chain.PackageAddress("gno.land/r/g163c3f80xdvfdxu6vzzx94hxrs42jesd4md8wnd/tavernbrawl/v2")
	alice   = testutils.TestAddress("alice")
	bob     = testutils.TestAddress("bob")
	carol   = testutils.TestAddress("carol")
	dave    = testutils.TestAddress("dave")
	erin    = testutils.TestAddress("erin")
	houseA  = testutils.TestAddress("house")
)

const (
	saltA = "alice-salt-0123456789"
	saltB = "bob-salt-0123456789ab"
	saltH = "house-salt-0123456789"
	stake = int64(1_000_000) // 1 GNOT
)

func balance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoins(who).AmountOf("ugnot")
}

func TestDuelKnockoutPaysWinner(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := CreateDuel(cross(cur), stake)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	JoinDuel(cross(cur), id)
	testing.SetOriginSend(nil)

	before := balance(alice)
	// Both start as brawlers (100 HP). Alice kicks, Bob punches: a brawler's
	// kick beats punch for 24, so Bob falls in round 5.
	for r := 1; r <= 5; r++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		Commit(cross(cur), id, CommitHash(id, r, alice, "kick", saltA))
		testing.SetRealm(testing.NewUserRealm(bob))
		Commit(cross(cur), id, CommitHash(id, r, bob, "punch", saltB))
		testing.SetRealm(testing.NewUserRealm(alice))
		Reveal(cross(cur), id, "kick", saltA)
		testing.SetRealm(testing.NewUserRealm(bob))
		Reveal(cross(cur), id, "punch", saltB)
	}

	f := mustFight(id)
	uassert.Equal(t, PhaseDone, f.Phase)
	uassert.Equal(t, 0, f.Winner)
	uassert.Equal(t, int64(0), f.HP[1])
	uassert.Equal(t, 5, len(f.History))
	pot := 2 * stake
	uassert.Equal(t, before+pot-pot*FeeBps/10000, balance(alice))
	uassert.Equal(t, 1, getProfile(alice).DuelWins)
	uassert.Equal(t, 1, getProfile(bob).DuelLosses)
}

func TestCopiedSealIsUseless(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := CreateDuel(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinDuel(cross(cur), id)

	sealA := CommitHash(id, 1, alice, "grab", saltA)
	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, sealA)
	// Bob copies Alice's seal, hoping to copy her move after she opens it.
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, sealA)

	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "grab", saltA)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "reveal does not match your seal", func() {
		Reveal(cross(cur), id, "grab", saltA)
	})
}

func TestTimeoutGoesToWhoeverActed(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := CreateDuel(cross(cur), stake)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	JoinDuel(cross(cur), id)
	testing.SetOriginSend(nil)

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, CommitHash(id, 1, alice, "block", saltA))

	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "nobody is out of time yet", func() {
		ClaimTimeout(cross(cur), id)
	})

	before := balance(alice)
	testing.SkipHeights(ActionWindow + 1)
	ClaimTimeout(cross(cur), id) // anyone may call it
	f := mustFight(id)
	uassert.Equal(t, 0, f.Winner)
	pot := 2 * stake
	uassert.Equal(t, before+pot-pot*FeeBps/10000, balance(alice))
}

func TestSpecialWithoutPowerFumbles(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := CreateDuel(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinDuel(cross(cur), id)

	testing.SetRealm(testing.NewUserRealm(alice))
	Commit(cross(cur), id, CommitHash(id, 1, alice, "special", saltA))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, CommitHash(id, 1, bob, "kick", saltB))
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, "special", saltA)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, "kick", saltB)

	f := mustFight(id)
	uassert.Equal(t, "fumble", f.History[0].Moves[0].String())
	uassert.Equal(t, int64(76), f.HP[0]) // a brawler's kick: 24
	uassert.Equal(t, int64(100), f.HP[1])
}

func TestBossFightAndUnlocks(cur realm, t *testing.T) {
	house = houseA
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)

	uassert.AbortsWithMessage(t, cur, "clear mush first", func() {
		StartBoss(cross(cur), "frost")
	})
	xp0 := getProfile(alice).XP
	id := StartBoss(cross(cur), "rusty")

	testing.SetRealm(testing.NewUserRealm(houseA))
	HouseCommit(cross(cur), id, CommitHash(id, 1, houseA, "grab", saltH))
	// Pip grabs every round, Alice punches: punch beats grab for 12. Pip has 90 HP.
	for r := 1; r <= 8; r++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		Play(cross(cur), id, "punch")
		testing.SetRealm(testing.NewUserRealm(houseA))
		HouseReveal(cross(cur), id, "grab", saltH, CommitHash(id, r+1, houseA, "grab", saltH))
	}

	f := mustFight(id)
	uassert.Equal(t, PhaseDone, f.Phase)
	uassert.Equal(t, 0, f.Winner)
	p := getProfile(alice)
	uassert.Equal(t, xp0+100, p.XP)
	uassert.True(t, hasCleared(p, "rusty"))

	// The next tavern is now open.
	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := StartBoss(cross(cur), "mush")
	uassert.Equal(t, PhaseHouse, mustFight(id2).Phase)
}

func TestHouseCannotSwitchMove(cur realm, t *testing.T) {
	house = houseA
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := StartBoss(cross(cur), "rusty")

	testing.SetRealm(testing.NewUserRealm(houseA))
	HouseCommit(cross(cur), id, CommitHash(id, 1, houseA, "grab", saltH))
	testing.SetRealm(testing.NewUserRealm(alice))
	Play(cross(cur), id, "punch")

	// Seeing Alice's punch, the house would like to switch to block.
	testing.SetRealm(testing.NewUserRealm(houseA))
	uassert.AbortsWithMessage(t, cur, "house reveal does not match its seal", func() {
		HouseReveal(cross(cur), id, "block", saltH, "")
	})
}

func TestOnlyHouseSealsBossMoves(cur realm, t *testing.T) {
	house = houseA
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	id := StartBoss(cross(cur), "rusty")
	uassert.AbortsWithMessage(t, cur, "only the house can do this", func() {
		HouseCommit(cross(cur), id, CommitHash(id, 1, alice, "grab", saltA))
	})
}

func TestRenderShowsFight(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	SetName(cross(cur), "Alice")
	id := CreateDuel(cross(cur), 0)
	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Brawl"))
	uassert.True(t, strings.Contains(home, "Alice"))
	uassert.True(t, strings.Contains(Render("fight/"+itoa(id)), "waiting for an opponent"))
	uassert.True(t, strings.Contains(OpenDuelsJSON(), "\"phase\":\"open\""))
}

func itoa(n int) string { return i64(int64(n)) }

/* ---------------- classes and charms (stage 3) ---------------- */

func TestClassSetsDuelHP(cur realm, t *testing.T) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(dave))
	SetClass(cross(cur), "tank")
	id := CreateDuel(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(erin))
	SetClass(cross(cur), "trickster")
	JoinDuel(cross(cur), id)

	f := mustFight(id)
	uassert.Equal(t, int64(120), f.MaxHP[0])
	uassert.Equal(t, int64(92), f.MaxHP[1])
	uassert.Equal(t, "tank", f.Fighters[0].Class.String())
	uassert.Equal(t, "trickster", f.Fighters[1].Class.String())

	// Changing class later does not change a fight already running.
	testing.SetRealm(testing.NewUserRealm(dave))
	SetClass(cross(cur), "brawler")
	uassert.Equal(t, "tank", mustFight(id).Fighters[0].Class.String())
}

func TestUnknownClassRejected(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, "unknown class: use brawler, tank or trickster", func() {
		SetClass(cross(cur), "wizard")
	})
}

func TestCharmMustBeOwned(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(erin))
	uassert.AbortsWithMessage(t, cur, "you don't have that charm yet", func() {
		EquipCharm(cross(cur), "lucky-mug")
	})
	EquipCharm(cross(cur), "none") // an empty slot is always allowed
}

func TestBossGivesCharm(cur realm, t *testing.T) {
	house = houseA
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(erin)) // a trickster, 92 HP
	id := StartBoss(cross(cur), "rusty")
	testing.SetRealm(testing.NewUserRealm(houseA))
	HouseCommit(cross(cur), id, CommitHash(id, 1, houseA, "grab", saltH))
	for r := 1; r <= 8; r++ {
		testing.SetRealm(testing.NewUserRealm(erin))
		Play(cross(cur), id, "punch")
		testing.SetRealm(testing.NewUserRealm(houseA))
		HouseReveal(cross(cur), id, "grab", saltH, CommitHash(id, r+1, houseA, "grab", saltH))
	}
	uassert.Equal(t, 0, mustFight(id).Winner)
	p := getProfile(erin)
	uassert.True(t, ownsCharm(p, rules.LuckyMug))

	// Equip it: the next fight starts with 92 + 10 HP.
	testing.SetRealm(testing.NewUserRealm(erin))
	EquipCharm(cross(cur), "lucky-mug")
	id2 := StartBoss(cross(cur), "rusty")
	uassert.Equal(t, int64(102), mustFight(id2).MaxHP[0])
	uassert.True(t, strings.Contains(ProfileJSON(erin), "\"equipped\":\"lucky-mug\""))
}

func TestPlayerFightsJSON(cur realm, t *testing.T) {
	house = houseA
	testing.SetOriginSend(nil)
	frank := testutils.TestAddress("frank")
	testing.SetRealm(testing.NewUserRealm(frank))
	uassert.Equal(t, "[]", PlayerFightsJSON(frank))
	id := StartBoss(cross(cur), "rusty")
	uassert.Equal(t, id, LastFightID())
	js := PlayerFightsJSON(frank)
	uassert.True(t, strings.Contains(js, "\"id\":"+itoa(id)+","))
	uassert.True(t, strings.Contains(js, "\"phase\":\"house\""))
}

/* ---------------- chess clock ---------------- */
// testing.SkipHeights moves block time forward 5 seconds per block.

func TestClockRunsOutInDuel(cur realm, t *testing.T) {
	testing.IssueCoins(pkgAddr, chain.Coins{{"ugnot", 10_000_000}})
	gina, hal := testutils.TestAddress("gina"), testutils.TestAddress("hal")
	testing.SetRealm(testing.NewUserRealm(gina))
	testing.SetOriginSend(chain.Coins{{"ugnot", stake}})
	id := CreateDuel(cross(cur), stake)
	testing.SetRealm(testing.NewUserRealm(hal))
	JoinDuel(cross(cur), id)
	testing.SetOriginSend(nil)

	// Gina seals at once; Hal does nothing.
	testing.SetRealm(testing.NewUserRealm(gina))
	Commit(cross(cur), id, CommitHash(id, 1, gina, "kick", saltA))

	testing.SkipHeights(10) // 50 seconds: Hal still has 40
	uassert.AbortsWithMessage(t, cur, "nobody is out of time yet", func() {
		ClaimTimeout(cross(cur), id)
	})
	uassert.True(t, clockLeft(mustFight(id), 1) <= 40)
	uassert.Equal(t, StartClock, clockLeft(mustFight(id), 0)) // Gina's clock stopped

	uassert.True(t, strings.Contains(FightJSON(id), "\"outB\":false"))
	testing.SkipHeights(9) // 95 seconds in total: Hal is out
	uassert.True(t, strings.Contains(FightJSON(id), "\"outB\":true"))
	before := balance(gina)
	ClaimTimeout(cross(cur), id)
	f := mustFight(id)
	uassert.Equal(t, 0, f.Winner)
	uassert.Equal(t, "out of time", f.EndReason)
	pot := 2 * stake
	uassert.Equal(t, before+pot-pot*FeeBps/10000, balance(gina))
}

func TestClockChargesOnlyTheWaitingSideAndAddsIncrement(cur realm, t *testing.T) {
	ivy, jon := testutils.TestAddress("ivy"), testutils.TestAddress("jon")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(ivy))
	id := CreateDuel(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(jon))
	JoinDuel(cross(cur), id)

	testing.SkipHeights(4) // both took 20 seconds to seal
	testing.SetRealm(testing.NewUserRealm(ivy))
	Commit(cross(cur), id, CommitHash(id, 1, ivy, "grab", saltA))
	testing.SetRealm(testing.NewUserRealm(jon))
	Commit(cross(cur), id, CommitHash(id, 1, jon, "kick", saltB))

	testing.SkipHeights(2) // Ivy opens after 10 seconds, Jon after 10 more
	testing.SetRealm(testing.NewUserRealm(ivy))
	Reveal(cross(cur), id, "grab", saltA)
	testing.SkipHeights(2)
	testing.SetRealm(testing.NewUserRealm(jon))
	Reveal(cross(cur), id, "kick", saltB)

	f := mustFight(id)
	uassert.Equal(t, 2, f.Round)
	uassert.Equal(t, StartClock-20-10+ClockIncrement, f.Clock[0]) // 70
	uassert.Equal(t, StartClock-20-20+ClockIncrement, f.Clock[1]) // 60
}

func TestActingAfterClockRanOutIsRefused(cur realm, t *testing.T) {
	kim, lou := testutils.TestAddress("kim"), testutils.TestAddress("lou")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(kim))
	id := CreateDuel(cross(cur), 0)
	testing.SetRealm(testing.NewUserRealm(lou))
	JoinDuel(cross(cur), id)
	testing.SkipHeights(19) // 95 seconds
	testing.SetRealm(testing.NewUserRealm(kim))
	uassert.AbortsWithMessage(t, cur, "your clock ran out", func() {
		Commit(cross(cur), id, CommitHash(id, 1, kim, "kick", saltA))
	})
	// Both ran out: a draw, stakes back.
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, 2, mustFight(id).Winner)
}

func TestBossPlayerClock(cur realm, t *testing.T) {
	house = houseA
	mae := testutils.TestAddress("mae")
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(mae))
	id := StartBoss(cross(cur), "rusty")
	testing.SkipHeights(30) // the house takes its time: the player's clock isn't running
	uassert.Equal(t, StartClock, clockLeft(mustFight(id), 0))
	testing.SetRealm(testing.NewUserRealm(houseA))
	HouseCommit(cross(cur), id, CommitHash(id, 1, houseA, "grab", saltH))
	testing.SkipHeights(19) // now the player walks away
	ClaimTimeout(cross(cur), id)
	f := mustFight(id)
	uassert.Equal(t, 1, f.Winner)
	uassert.Equal(t, "out of time", f.EndReason)
}
