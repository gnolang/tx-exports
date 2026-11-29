// Unit tests for Tap Dojo. Tests call the internal functions directly
// with explicit addresses, the same pattern as Arena Fantasy. Tests
// share realm state, so every test uses its own addresses.
package tapdojo

import (
	"strings"
	"testing"
)

func check(t *testing.T, cond bool, msg string) {
	if !cond {
		t.Error(msg)
	}
}

func checkEq(t *testing.T, got, want int64, msg string) {
	if got != want {
		t.Errorf("%s: got %d, want %d", msg, got, want)
	}
}

func mustPanic(t *testing.T, msg string, f func()) {
	defer func() {
		if recover() == nil {
			t.Error("expected panic: " + msg)
		}
	}()
	f()
}

func TestRegisterStarter(t *testing.T) {
	alice := address("g1tapdojoalice0000000000000000000000")
	register(alice, 2)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.level), 1, "new player is level 1")
	checkEq(t, ps.xp, 0, "new player has 0 XP")
	checkEq(t, int64(ps.fighter), 2, "starter fighter is 2")
	checkEq(t, int64(tapPowerOf(ps)), 1, "starting tap power is 1")
	check(t, ps.unlocked[1] && ps.unlocked[2] && ps.unlocked[3], "all 3 commons unlocked at register")
	check(t, !ps.unlocked[4], "rare locked at register")
}

func TestRegisterBadStarter(t *testing.T) {
	mustPanic(t, "starter 0", func() {
		register(address("g1tapdojobad00000000000000000000000"), 0)
	})
	mustPanic(t, "starter 4", func() {
		register(address("g1tapdojobad40000000000000000000000"), 4)
	})
}

func TestRegisterTwice(t *testing.T) {
	alice := address("g1tapdojotwice000000000000000000000")
	register(alice, 1)
	mustPanic(t, "register twice", func() {
		register(alice, 1)
	})
}

func TestLevelMath(t *testing.T) {
	checkEq(t, int64(levelFor(0)), 1, "0 XP is level 1")
	checkEq(t, int64(levelFor(99)), 1, "99 XP is level 1")
	checkEq(t, int64(levelFor(100)), 2, "100 XP is level 2")
	checkEq(t, int64(levelFor(299)), 2, "299 XP is level 2")
	checkEq(t, int64(levelFor(300)), 3, "300 XP is level 3")
	checkEq(t, int64(levelFor(999)), 4, "999 XP is level 4")
	checkEq(t, int64(levelFor(1000)), 5, "1000 XP is level 5")
	checkEq(t, int64(levelFor(1500)), 6, "1500 XP is level 6")
}

func TestTapPowerByLevel(t *testing.T) {
	alice := address("g1tapdojopower00000000000000000000")
	register(alice, 1)
	claimXP(alice, 1000) // 1000 total XP, level 5
	checkEq(t, int64(mustPlayer(alice).level), 5, "1000 XP is level 5")
	checkEq(t, int64(tapPowerOf(mustPlayer(alice))), 1, "tap power still 1 at level 5")
	claimXP(alice, 500) // 1500 total XP, level 6
	checkEq(t, int64(mustPlayer(alice).level), 6, "1500 XP is level 6")
	checkEq(t, int64(tapPowerOf(mustPlayer(alice))), 2, "tap power 2 at level 6")
}

func TestClaimXP(t *testing.T) {
	alice := address("g1tapdojoclaim00000000000000000000")
	register(alice, 1)
	claimXP(alice, 100)
	ps := mustPlayer(alice)
	checkEq(t, ps.xp, 100, "100 taps bank 100 XP at power 1")
	checkEq(t, ps.totalEarned, 100, "total is 100")
	checkEq(t, int64(ps.level), 2, "100 XP is level 2")
	// Claiming again adds, never double-counts the same taps.
	claimXP(alice, 100)
	checkEq(t, mustPlayer(alice).totalEarned, 200, "two claims of 100 total 200, not 400")
}

func TestClaimCap(t *testing.T) {
	alice := address("g1tapdojocap0000000000000000000000")
	register(alice, 1)
	mustPanic(t, "1001 taps", func() {
		claimXP(alice, 1001)
	})
	mustPanic(t, "negative taps", func() {
		claimXP(alice, -1)
	})
	claimXP(alice, 1000)
	checkEq(t, mustPlayer(alice).totalEarned, 1000, "1000 taps claim fine")
}

func TestTrainCost(t *testing.T) {
	alice := address("g1tapdojotrain0000000000000000000")
	register(alice, 1)
	mustPanic(t, "train with 0 XP", func() {
		train(alice)
	})
	claimXP(alice, 100)
	train(alice)
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.trainBonus), 1, "train gives +1 bonus")
	checkEq(t, int64(tapPowerOf(ps)), 2, "tap power is 2 after one train")
	checkEq(t, ps.xp, 0, "train spent all 100 XP")
	checkEq(t, ps.totalEarned, 100, "total stays 100, level never drops from training")
	// Second train costs 100 x power 2 = 200.
	mustPanic(t, "second train with 0 XP", func() {
		train(alice)
	})
	claimXP(alice, 100) // 100 XP at power 2 banks 200
	train(alice)
	checkEq(t, int64(mustPlayer(alice).trainBonus), 2, "second train gives +1 bonus")
	checkEq(t, int64(tapPowerOf(mustPlayer(alice))), 3, "tap power is 3 after two trains")
}

func TestBossFightWin(t *testing.T) {
	alice := address("g1tapdojobosswin00000000000000000")
	register(alice, 1)
	bossFight(alice, 100) // 100 damage at power 1
	ps := mustPlayer(alice)
	checkEq(t, int64(ps.bossHP), 900, "boss at 900 after 100 damage")
	check(t, !ps.bossWon, "boss not won yet")
	bossFight(alice, 900) // 900 more damage, boss falls
	ps = mustPlayer(alice)
	checkEq(t, int64(ps.bossHP), 0, "boss at 0 HP")
	check(t, ps.bossWon, "boss won")
	checkEq(t, ps.totalEarned, 200, "win pays +200 XP bonus")
	// No second bonus the same day.
	bossFight(alice, 1000)
	checkEq(t, mustPlayer(alice).totalEarned, 200, "no second win bonus same day")
}

func TestBossTap(t *testing.T) {
	alice := address("g1tapdojobosstap0000000000000000")
	register(alice, 1)
	bossTap(alice)
	checkEq(t, int64(mustPlayer(alice).bossHP), 999, "one tap deals 1 damage at power 1")
}

func TestBossFightCap(t *testing.T) {
	alice := address("g1tapdojobosscap000000000000000")
	register(alice, 1)
	mustPanic(t, "1001 boss taps", func() {
		bossFight(alice, 1001)
	})
}

func TestUnlockThresholds(t *testing.T) {
	alice := address("g1tapdojounlock00000000000000000")
	register(alice, 1)
	mustPanic(t, "rare at level 1", func() {
		unlockFighter(alice, 4)
	})
	mustPanic(t, "switch to locked rare", func() {
		switchFighter(alice, 4)
	})
	claimXP(alice, 1000) // 1000 total, level 5
	checkEq(t, int64(mustPlayer(alice).level), 5, "1000 XP is level 5")
	unlockFighter(alice, 4)
	switchFighter(alice, 4)
	checkEq(t, int64(mustPlayer(alice).fighter), 4, "switched to rare at level 5")
	mustPanic(t, "epic at level 5", func() {
		unlockFighter(alice, 7)
	})
	mustPanic(t, "legendary at level 5", func() {
		unlockFighter(alice, 10)
	})
	// Tap power grows with level, so claim in a loop until level 10.
	for i := 0; i < 30 && mustPlayer(alice).level < 10; i++ {
		claimXP(alice, 1000)
	}
	check(t, mustPlayer(alice).level >= 10, "reached level 10")
	unlockFighter(alice, 7)
	check(t, mustPlayer(alice).unlocked[7], "epic unlocks at level 10")
	mustPanic(t, "legendary at level 10", func() {
		unlockFighter(alice, 10)
	})
	for i := 0; i < 30 && mustPlayer(alice).level < 20; i++ {
		claimXP(alice, 1000)
	}
	check(t, mustPlayer(alice).level >= 20, "reached level 20")
	unlockFighter(alice, 10)
	check(t, mustPlayer(alice).unlocked[10], "legendary unlocks at level 20")
	mustPanic(t, "unknown fighter 11", func() {
		unlockFighter(alice, 11)
	})
}

func TestLeaderboard(t *testing.T) {
	a := address("g1tapdojoleada0000000000000000000")
	b := address("g1tapdojoleadb0000000000000000000")
	register(a, 1)
	register(b, 2)
	claimXP(a, 100)
	claimXP(b, 300)
	// Leaderboard is global and shared with other tests, so find
	// these two players and check their relative order, not the top.
	rows := Leaderboard()
	posA, posB := -1, -1
	for i, p := range rows {
		if p.user == a {
			posA = i
		}
		if p.user == b {
			posB = i
		}
	}
	check(t, posA >= 0 && posB >= 0, "both players appear on the leaderboard")
	check(t, posB < posA, "higher XP player ranks above lower XP player")
}

func TestRender(t *testing.T) {
	alice := address("g1tapdojorender0000000000000000")
	register(alice, 3)
	claimXP(alice, 50)
	out := Render("g1tapdojorender0000000000000000")
	check(t, strings.Contains(out, "LEVEL 1"), "render shows level 1")
	check(t, strings.Contains(out, "XP 50"), "render shows 50 XP")
	check(t, strings.Contains(out, "FIGHTER 3"), "render shows fighter 3")
	boss := Render("boss/g1tapdojorender0000000000000000")
	check(t, strings.Contains(boss, "BOSS 1000 1000"), "boss render shows full HP")
	fighters := Render("fighters/g1tapdojorender0000000000000000")
	check(t, strings.Contains(fighters, "FIGHTER 1 Daichi Mori Common 1"), "fighters render lists Daichi unlocked")
	check(t, strings.Contains(fighters, "FIGHTER 10 Sora Amakaze Legendary 0"), "fighters render lists Sora locked")
	lb := Render("leaderboard")
	check(t, strings.Contains(lb, "LEADER"), "leaderboard render has rows")
}
