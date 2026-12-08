package cultivation

import (
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

// mkChar creates a character for addr as a user call.
func mkChar(cur realm, addr address, name string) {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
}

// cultivateOnce cultivates addr once at the given height.
func cultivateOnce(cur realm, addr address, height int64) {
	testing.SetOriginCaller(addr)
	testing.SetHeight(height)
	Cultivate(cross(cur))
}

// cultivateN cultivates n times, starting at height, stepping 5 blocks
// (the cooldown) between sessions.
func cultivateN(cur realm, addr address, n int, height int64) {
	for i := 0; i < n; i++ {
		cultivateOnce(cur, addr, height+int64(i)*5)
	}
}

// breakthroughOnce attempts a breakthrough for addr at the given height.
func breakthroughOnce(cur realm, addr address, height int64) (bool, string) {
	testing.SetOriginCaller(addr)
	testing.SetHeight(height)
	return Breakthrough(cross(cur))
}

// advanceToStage2 grinds a fresh character to Qi Gathering (stage 2):
// 7 cultivates (56 XP), breakthrough to Body Tempering, 18 cultivates
// (150 XP), breakthrough to Qi Gathering. Ends at XP 0, spirit 90
// (restored to the stage-2 max on breakthrough; see players.SetStage).
func advanceToStage2(cur realm, t *testing.T, addr address, height int64) {
	cultivateN(cur, addr, 7, height)
	ok, msg := breakthroughOnce(cur, addr, height+35)
	if !ok {
		t.Errorf("expected first breakthrough to succeed, got %q", msg)
	}
	cultivateN(cur, addr, 18, height+40)
	ok, msg = breakthroughOnce(cur, addr, height+130)
	if !ok {
		t.Errorf("expected second breakthrough to succeed, got %q", msg)
	}
	if players.GetPlayer(addr).Stage != types.StageQiGathering {
		t.Errorf("expected stage Qi Gathering, got %s", players.GetPlayer(addr).Stage.Name())
	}
}

func TestCultivateHappyPath(cur realm, t *testing.T) {
	alice := address("g1culta00000000000000000000000000000000000")
	mkChar(cur, alice, "Alice")
	testing.SetHeight(100)
	before := players.GetPlayer(alice)
	testing.SetOriginCaller(alice)
	msg := Cultivate(cross(cur))
	if !strings.Contains(msg, "+8 XP") {
		t.Errorf("expected +8 XP message, got %q", msg)
	}
	after := players.GetPlayer(alice)
	if after.XP != before.XP+8 {
		t.Errorf("expected XP %d, got %d", before.XP+8, after.XP)
	}
	// Spirit starts full (50/50), so the +5 is capped away.
	if after.Spirit != 50 {
		t.Errorf("expected spirit capped at 50, got %d", after.Spirit)
	}
	// Spend spirit via a breakthrough, then cultivate again to see the +5.
	cultivateN(cur, alice, 6, 105) // XP 8+48 = 56
	ok, msg := breakthroughOnce(cur, alice, 135)
	if !ok {
		t.Errorf("expected first breakthrough to succeed, got %q", msg)
	}
	if !strings.Contains(msg, "ascended to Body Tempering") {
		t.Errorf("expected ascension message, got %q", msg)
	}
	p := players.GetPlayer(alice)
	if p.Stage != types.StageBodyTempering || p.XP != 6 || p.Spirit != 60 {
		t.Errorf("unexpected state after breakthrough: stage %s XP %d spirit %d (want stage 1 XP 6 spirit 60, restored to new max)", p.Stage.Name(), p.XP, p.Spirit)
	}
	if p.Breakthroughs != 1 || p.FailedBreakthroughs != 0 {
		t.Errorf("expected 1 breakthrough / 0 failed, got %d / %d", p.Breakthroughs, p.FailedBreakthroughs)
	}
	cultivateOnce(cur, alice, 140)
	p = players.GetPlayer(alice)
	if p.XP != 14 || p.Spirit != 60 {
		t.Errorf("expected XP 14 spirit 60 (capped at new max) after second cultivate, got XP %d spirit %d", p.XP, p.Spirit)
	}
}

func TestCultivateCooldown(cur realm, t *testing.T) {
	bob := address("g1cultb00000000000000000000000000000000000")
	mkChar(cur, bob, "Bob")
	cultivateOnce(cur, bob, 200)
	before := players.GetPlayer(bob)
	for _, h := range []int64{200, 201, 204} {
		testing.SetOriginCaller(bob)
		testing.SetHeight(h)
		aborted := revive(func() {
			Cultivate(cross(cur))
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, "still recovering") {
			t.Errorf("height %d: expected still-recovering abort, got %#v", h, aborted)
		}
	}
	if players.GetPlayer(bob).XP != before.XP {
		t.Errorf("expected XP unchanged after rejected cultivates, got %d (was %d)", players.GetPlayer(bob).XP, before.XP)
	}
	cultivateOnce(cur, bob, 205)
	if players.GetPlayer(bob).XP != before.XP+8 {
		t.Errorf("expected cultivate to succeed at height 205 (cooldown 5)")
	}
}

func TestCultivateNoCharacter(cur realm, t *testing.T) {
	ghost := address("g1cultg00000000000000000000000000000000000")
	testing.SetOriginCaller(ghost)
	testing.SetHeight(300)
	aborted := revive(func() {
		Cultivate(cross(cur))
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort for Cultivate, got %#v", aborted)
	}
	aborted = revive(func() {
		Breakthrough(cross(cur))
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort for Breakthrough, got %#v", aborted)
	}
}

func TestBreakthroughSuccess(cur realm, t *testing.T) {
	carol := address("g1cultc00000000000000000000000000000000000")
	mkChar(cur, carol, "Carol")
	advanceToStage2(cur, t, carol, 400)
	p := players.GetPlayer(carol)
	if p.Stage != types.StageQiGathering {
		t.Errorf("expected stage Qi Gathering, got %s", p.Stage.Name())
	}
	if p.Breakthroughs != 2 || p.FailedBreakthroughs != 0 {
		t.Errorf("expected 2 breakthroughs / 0 failed, got %d / %d", p.Breakthroughs, p.FailedBreakthroughs)
	}
	if p.XP != 0 || p.Spirit != 90 {
		t.Errorf("expected XP 0 spirit 90 (restored to stage-2 max) after two breakthroughs, got XP %d spirit %d", p.XP, p.Spirit)
	}
}

func TestBreakthroughInsufficientXP(cur realm, t *testing.T) {
	dave := address("g1cultd00000000000000000000000000000000000")
	mkChar(cur, dave, "Dave")
	testing.SetOriginCaller(dave)
	testing.SetHeight(600)
	aborted := revive(func() {
		Breakthrough(cross(cur))
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "insufficient XP") {
		t.Errorf("expected insufficient-XP abort, got %#v", aborted)
	}
	p := players.GetPlayer(dave)
	if p.XP != 0 || p.Stage != types.StageMortal || p.Breakthroughs != 0 || p.FailedBreakthroughs != 0 {
		t.Errorf("expected no state change after rejected breakthrough: %+v", p)
	}
}

func TestBreakthroughInsufficientSpirit(cur realm, t *testing.T) {
	erin := address("g1culte00000000000000000000000000000000000")
	mkChar(cur, erin, "Erin")
	advanceToStage2(cur, t, erin, 700)
	// Grind 400 XP for the stage-2 breakthrough; spirit refills to the
	// stage-2 max (90) while cultivating.
	cultivateN(cur, erin, 50, 835)
	p := players.GetPlayer(erin)
	if p.XP != 400 || p.Spirit != 90 {
		t.Errorf("setup: expected XP 400 spirit 90, got XP %d spirit %d", p.XP, p.Spirit)
	}
	// Drain spirit by learning techniques (no XP involved): ninefold-temper
	// x3 (30 spirit) + silent-mountain x5 (25 spirit) = 55, leaving 35.
	testing.SetOriginCaller(erin)
	for i := 0; i < 3; i++ {
		techniques.LearnTechnique(cross(cur), "ninefold-temper")
	}
	for i := 0; i < 5; i++ {
		techniques.LearnTechnique(cross(cur), "silent-mountain")
	}
	p = players.GetPlayer(erin)
	if p.Spirit != 35 {
		t.Errorf("setup: expected spirit 35 after draining, got %d", p.Spirit)
	}
	testing.SetOriginCaller(erin)
	testing.SetHeight(1100)
	aborted := revive(func() {
		Breakthrough(cross(cur))
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "insufficient spirit") {
		t.Errorf("expected insufficient-spirit abort, got %#v", aborted)
	}
	after := players.GetPlayer(erin)
	if after.XP != 400 || after.Spirit != 35 || after.Stage != types.StageQiGathering || after.FailedBreakthroughs != 0 {
		t.Errorf("expected no state change after rejected breakthrough: %+v", after)
	}
}

// TestBreakthroughRollOutcomes pins the deterministic roll math the
// Breakthrough implementation relies on: for a fixed address and attempt
// count, some heights pass a 90% chance and some fail it, so a player can
// pick an auspicious hour with testing.SetHeight. The failure branch itself
// is exercised end-to-end in the world realm's integration test
// (TestBreakthroughFailureThenSuccess), now that stage-based spirit caps
// (rules.MaxSpiritForStage) make the stage-2 requirement of 80 spirit
// reachable.
func TestBreakthroughRollOutcomes(cur realm, t *testing.T) {
	addr := address("g1cultf00000000000000000000000000000000000")
	pass, fail := int64(-1), int64(-1)
	for h := int64(0); h < 500; h++ {
		r := rules.BreakthroughRoll(h, addr, 0)
		if r < 90 && pass < 0 {
			pass = h
		}
		if r >= 90 && fail < 0 {
			fail = h
		}
		if pass >= 0 && fail >= 0 {
			break
		}
	}
	if pass < 0 || fail < 0 {
		t.Errorf("expected both roll outcomes within 500 heights, pass=%d fail=%d", pass, fail)
		return
	}
	if got := rules.BreakthroughRoll(pass, addr, 0); got >= 90 {
		t.Errorf("passing height %d rolled %d, want < 90", pass, got)
	}
	if got := rules.BreakthroughRoll(fail, addr, 0); got < 90 {
		t.Errorf("failing height %d rolled %d, want >= 90", fail, got)
	}
}

func TestRequirementsAndStageName(cur realm, t *testing.T) {
	xp, spirit, matID, matAmt, chance := Requirements(types.StageMortal)
	if xp != 50 || spirit != 20 || matID != "" || matAmt != 0 || chance != 100 {
		t.Errorf("Mortal requirements wrong: %d XP %d spirit %q x%d %d%%", xp, spirit, matID, matAmt, chance)
	}
	xp, spirit, matID, matAmt, chance = Requirements(types.StageQiGathering)
	if xp != 400 || spirit != 80 || matID != "spirit_stone" || matAmt != 1 || chance != 90 {
		t.Errorf("Qi Gathering requirements wrong: %d XP %d spirit %q x%d %d%%", xp, spirit, matID, matAmt, chance)
	}
	xp, spirit, matID, matAmt, chance = Requirements(types.StageBodyTempering)
	if xp != 150 || spirit != 40 || matID != "" || matAmt != 0 || chance != 100 {
		t.Errorf("Body Tempering requirements wrong: %d XP %d spirit %q x%d %d%%", xp, spirit, matID, matAmt, chance)
	}
	if StageName(types.StageMortal) != "Mortal" {
		t.Errorf("expected stage name Mortal, got %q", StageName(types.StageMortal))
	}
	if StageName(types.StageGoldenCore) != "Golden Core" {
		t.Errorf("expected stage name Golden Core, got %q", StageName(types.StageGoldenCore))
	}
	if StageName(types.StageAscendant) != "Ascendant" {
		t.Errorf("expected stage name Ascendant, got %q", StageName(types.StageAscendant))
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Cultivation") || !strings.Contains(home, "Body Tempering") || !strings.Contains(home, "Breakthrough") {
		t.Errorf("home render missing stage table: %q", home)
	}
	if !strings.Contains(home, "90%") {
		t.Errorf("home render missing chance column: %q", home)
	}
	// UP-17/UP-22: the gains text says "up to +5 spirit" (the reply
	// reports the spirit actually gained).
	if !strings.Contains(home, "up to +5 spirit") {
		t.Errorf("home render missing honest gains text: %q", home)
	}
	frank := address("g1cultk00000000000000000000000000000000000")
	mkChar(cur, frank, "Frank")
	prof := Render("player/" + frank.String())
	if !strings.Contains(prof, "Frank") || !strings.Contains(prof, "Mortal") {
		t.Errorf("player render missing name/stage: %q", prof)
	}
	if !strings.Contains(prof, "Body Tempering") || !strings.Contains(prof, "50") {
		t.Errorf("player render missing next-breakthrough requirements: %q", prof)
	}
	unknown := Render("player/g1ghost00000000000000000000000000000000000")
	if !strings.Contains(unknown, "Unknown cultivator") {
		t.Errorf("expected unknown-cultivator page, got %q", unknown)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
}

// TestRenderCultivateReadiness (UP-09): the cultivation player page must
// show readiness — "ready now" or remaining blocks + ready-at height —
// against the current height, not just the last session height.
func TestRenderCultivateReadiness(cur realm, t *testing.T) {
	rdy := address("g1rdy0000000000000000000000000000000000000")
	mkChar(cur, rdy, "Rdy")
	// Never cultivated: ready now.
	prof := Render("player/" + rdy.String())
	if !strings.Contains(prof, "Cultivate: ready now") {
		t.Errorf("fresh character must be ready to cultivate: %q", prof)
	}
	if strings.Contains(prof, "Last cultivated at height") {
		t.Errorf("player page must not print the bare last-session height: %q", prof)
	}
	// Cultivate at height 5000; at 5002 three blocks remain (ready at 5005).
	cultivateOnce(cur, rdy, 5000)
	testing.SetHeight(5002)
	prof = Render("player/" + rdy.String())
	if !strings.Contains(prof, "Cultivate: ready in 3 blocks (height 5005)") {
		t.Errorf("expected 3-block readiness at height 5002: %q", prof)
	}
	// At exactly 5005 the cooldown has passed: ready now.
	testing.SetHeight(5005)
	prof = Render("player/" + rdy.String())
	if !strings.Contains(prof, "Cultivate: ready now") {
		t.Errorf("expected ready-now at height 5005: %q", prof)
	}
	// The read-only getter backs the same arithmetic (UP-09: the world
	// dashboard aggregates it).
	if last, ok := LastCultivateHeight(rdy); !ok || last != 5000 {
		t.Errorf("expected LastCultivateHeight 5000, got %d (ok %v)", last, ok)
	}
	if _, ok := LastCultivateHeight(address("g1ghost0000000000000000000000000000000000")); ok {
		t.Errorf("expected no last-cultivate height for a stranger")
	}
}

// TestCultivateSpiritMessage (UP-17): Cultivate reports the spirit
// actually gained, not the nominal +5. At full spirit the reply says
// +0; after spending 5 spirit it says +5 again. (A partial gain of 1-4
// is unreachable through current tuning — every spirit amount in the
// game is a multiple of 5 — so the +0/+5 cases pin the behavior; the
// cap arithmetic is the same code path either way.)
func TestCultivateSpiritMessage(cur realm, t *testing.T) {
	grace := address("g1cultm00000000000000000000000000000000000")
	mkChar(cur, grace, "Grace")
	testing.SetOriginCaller(grace)
	testing.SetHeight(3000)
	msg := Cultivate(cross(cur))
	if !strings.Contains(msg, "+8 XP, +0 spirit") {
		t.Errorf("expected '+8 XP, +0 spirit' at full spirit, got %q", msg)
	}
	techniques.LearnTechnique(cross(cur), "silent-mountain")
	if players.GetPlayer(grace).Spirit != 45 {
		t.Fatalf("setup: expected spirit 45 after learning, got %d", players.GetPlayer(grace).Spirit)
	}
	testing.SetHeight(3005)
	msg = Cultivate(cross(cur))
	if !strings.Contains(msg, "+8 XP, +5 spirit") {
		t.Errorf("expected '+8 XP, +5 spirit' after spending, got %q", msg)
	}
	if players.GetPlayer(grace).Spirit != 50 {
		t.Errorf("expected spirit back to 50, got %d", players.GetPlayer(grace).Spirit)
	}
}
