package techniques

import (
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

// mkChar creates a character for addr as a user call.
func mkChar(cur realm, addr address, name string) {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
}

// learnOnce learns (or levels up) one technique for addr as a user call.
func learnOnce(cur realm, addr address, techID string) {
	testing.SetOriginCaller(addr)
	LearnTechnique(cross(cur), techID)
}

// advanceToStage2 grinds a fresh character to Qi Gathering (stage 2) via
// the cultivation realm: 7 cultivates, breakthrough, 18 cultivates,
// breakthrough. Ends at XP 0, spirit 10. Test-only setup: the techniques
// realm itself never imports cultivation (that would break the dependency
// graph); only this test file does, to build stage-gated fixtures.
func advanceToStage2(cur realm, t *testing.T, addr address, height int64) {
	for i := 0; i < 7; i++ {
		testing.SetOriginCaller(addr)
		testing.SetHeight(height + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
	testing.SetOriginCaller(addr)
	testing.SetHeight(height + 35)
	ok, msg := cultivation.Breakthrough(cross(cur))
	if !ok {
		t.Errorf("expected first breakthrough to succeed, got %q", msg)
	}
	for i := 0; i < 18; i++ {
		testing.SetOriginCaller(addr)
		testing.SetHeight(height + 40 + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
	testing.SetOriginCaller(addr)
	testing.SetHeight(height + 130)
	ok, msg = cultivation.Breakthrough(cross(cur))
	if !ok {
		t.Errorf("expected second breakthrough to succeed, got %q", msg)
	}
	if players.GetPlayer(addr).Stage != types.StageQiGathering {
		t.Errorf("expected stage Qi Gathering, got %s", players.GetPlayer(addr).Stage.Name())
	}
}

func TestLearnTechniqueHappyPath(cur realm, t *testing.T) {
	alice := address("g1techa00000000000000000000000000000000000")
	mkChar(cur, alice, "Alice")
	learnOnce(cur, alice, "silent-mountain")
	if GetLevel(alice, "silent-mountain") != 1 {
		t.Errorf("expected silent-mountain level 1, got %d", GetLevel(alice, "silent-mountain"))
	}
	if players.GetPlayer(alice).Spirit != 45 {
		t.Errorf("expected spirit 45 after one 5-cost learn, got %d", players.GetPlayer(alice).Spirit)
	}
	learnOnce(cur, alice, "silent-mountain")
	if GetLevel(alice, "silent-mountain") != 2 {
		t.Errorf("expected silent-mountain level 2 after level-up, got %d", GetLevel(alice, "silent-mountain"))
	}
	learnOnce(cur, alice, "ninefold-temper")
	if GetLevel(alice, "ninefold-temper") != 1 {
		t.Errorf("expected ninefold-temper level 1, got %d", GetLevel(alice, "ninefold-temper"))
	}
	if players.GetPlayer(alice).Spirit != 30 {
		t.Errorf("expected spirit 30 after 5+5+10 costs, got %d", players.GetPlayer(alice).Spirit)
	}
	mine := LearnedList(alice)
	if mine["silent-mountain"] != 2 || mine["ninefold-temper"] != 1 {
		t.Errorf("unexpected learned list: %+v", mine)
	}
}

func TestLearnTechniqueLevelCap(cur realm, t *testing.T) {
	bob := address("g1techb00000000000000000000000000000000000")
	mkChar(cur, bob, "Bob")
	for i := 0; i < 5; i++ {
		learnOnce(cur, bob, "silent-mountain")
	}
	if GetLevel(bob, "silent-mountain") != 5 {
		t.Errorf("expected silent-mountain level 5 (max), got %d", GetLevel(bob, "silent-mountain"))
	}
	testing.SetOriginCaller(bob)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "silent-mountain")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "max level") {
		t.Errorf("expected max-level abort, got %#v", aborted)
	}
	if GetLevel(bob, "silent-mountain") != 5 || players.GetPlayer(bob).Spirit != 25 {
		t.Errorf("expected no state change after rejected level-up: level %d spirit %d", GetLevel(bob, "silent-mountain"), players.GetPlayer(bob).Spirit)
	}

	carol := address("g1techc00000000000000000000000000000000000")
	mkChar(cur, carol, "Carol")
	for i := 0; i < 3; i++ {
		learnOnce(cur, carol, "ninefold-temper")
	}
	testing.SetOriginCaller(carol)
	aborted = revive(func() {
		LearnTechnique(cross(cur), "ninefold-temper")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "max level") {
		t.Errorf("expected max-level abort for ninefold-temper, got %#v", aborted)
	}
	if GetLevel(carol, "ninefold-temper") != 3 {
		t.Errorf("expected ninefold-temper level 3, got %d", GetLevel(carol, "ninefold-temper"))
	}
}

func TestLearnTechniqueUnknown(cur realm, t *testing.T) {
	dave := address("g1techd00000000000000000000000000000000000")
	mkChar(cur, dave, "Dave")
	testing.SetOriginCaller(dave)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "no-such-art")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unknown technique") {
		t.Errorf("expected unknown-technique abort, got %#v", aborted)
	}
}

func TestLearnTechniqueNoCharacter(cur realm, t *testing.T) {
	ghost := address("g1techg00000000000000000000000000000000000")
	testing.SetOriginCaller(ghost)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "silent-mountain")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}
}

func TestLearnTechniqueStageRequirement(cur realm, t *testing.T) {
	erin := address("g1teche00000000000000000000000000000000000")
	mkChar(cur, erin, "Erin")
	testing.SetOriginCaller(erin)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "void-step")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires stage") {
		t.Errorf("expected stage-requirement abort for void-step, got %#v", aborted)
	}
	aborted = revive(func() {
		LearnTechnique(cross(cur), "celestial-flame")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "requires stage") {
		t.Errorf("expected stage-requirement abort for celestial-flame, got %#v", aborted)
	}
	if GetLevel(erin, "void-step") != 0 || GetLevel(erin, "celestial-flame") != 0 {
		t.Errorf("expected no techniques learned after rejected attempts")
	}
}

func TestLearnTechniquePrereq(cur realm, t *testing.T) {
	frank := address("g1techf00000000000000000000000000000000000")
	mkChar(cur, frank, "Frank")
	advanceToStage2(cur, t, frank, 100)
	// Stage is met (Qi Gathering) but the prereq is not learned.
	testing.SetOriginCaller(frank)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "void-step")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires first learning") {
		t.Errorf("expected prereq abort for void-step, got %#v", aborted)
	}
	// Learn the prereq (costs 10 spirit), then drain the rest of the
	// learnable spirit: silent-mountain x5 (25) + ninefold-temper x2 (20).
	// 90 - 10 - 25 - 20 = 35.
	before := players.GetPlayer(frank).Spirit
	learnOnce(cur, frank, "ninefold-temper")
	if got := players.GetPlayer(frank).Spirit; got != before-10 {
		t.Errorf("expected spirit %d after ninefold-temper, got %d", before-10, got)
	}
	for i := 0; i < 5; i++ {
		learnOnce(cur, frank, "silent-mountain")
	}
	learnOnce(cur, frank, "ninefold-temper")
	learnOnce(cur, frank, "ninefold-temper")
	if players.GetPlayer(frank).Spirit != 35 {
		t.Errorf("expected spirit 35 after draining via learns, got %d", players.GetPlayer(frank).Spirit)
	}
	// Regain spirit with 5 cultivates (+25 -> 60), then void-step (25).
	for i := 0; i < 5; i++ {
		testing.SetOriginCaller(frank)
		testing.SetHeight(235 + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
	if players.GetPlayer(frank).Spirit != 60 {
		t.Errorf("expected spirit 60 after 5 cultivates, got %d", players.GetPlayer(frank).Spirit)
	}
	learnOnce(cur, frank, "void-step")
	if GetLevel(frank, "void-step") != 1 {
		t.Errorf("expected void-step level 1 after meeting prereq, got %d", GetLevel(frank, "void-step"))
	}
	if players.GetPlayer(frank).Spirit != 35 {
		t.Errorf("expected spirit 35 after void-step (cost 25), got %d", players.GetPlayer(frank).Spirit)
	}
}

func TestLearnTechniqueSectRestriction(cur realm, t *testing.T) {
	henry := address("g1techh00000000000000000000000000000000000")
	mkChar(cur, henry, "Henry")
	advanceToStage2(cur, t, henry, 400)
	// Stage is met (Qi Gathering) but Henry is in no sect (SectID 0).
	testing.SetOriginCaller(henry)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "azure-dragon")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "bound to sect") {
		t.Errorf("expected sect-restriction abort for azure-dragon, got %#v", aborted)
	}
	if GetLevel(henry, "azure-dragon") != 0 || players.GetPlayer(henry).Spirit != 90 {
		t.Errorf("expected no state change after rejected sect technique: level %d spirit %d", GetLevel(henry, "azure-dragon"), players.GetPlayer(henry).Spirit)
	}
}

func TestLearnTechniqueInsufficientSpirit(cur realm, t *testing.T) {
	ivan := address("g1techi00000000000000000000000000000000000")
	mkChar(cur, ivan, "Ivan")
	for i := 0; i < 5; i++ {
		learnOnce(cur, ivan, "silent-mountain")
	}
	learnOnce(cur, ivan, "ninefold-temper")
	learnOnce(cur, ivan, "ninefold-temper")
	if players.GetPlayer(ivan).Spirit != 5 {
		t.Errorf("setup: expected spirit 5, got %d", players.GetPlayer(ivan).Spirit)
	}
	testing.SetOriginCaller(ivan)
	aborted := revive(func() {
		LearnTechnique(cross(cur), "ninefold-temper")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "insufficient spirit") {
		t.Errorf("expected insufficient-spirit abort, got %#v", aborted)
	}
	if GetLevel(ivan, "ninefold-temper") != 2 || players.GetPlayer(ivan).Spirit != 5 {
		t.Errorf("expected no state change after rejected learn: level %d spirit %d", GetLevel(ivan, "ninefold-temper"), players.GetPlayer(ivan).Spirit)
	}
}

func TestGrantTechniqueUnauthorized(cur realm, t *testing.T) {
	judy := address("g1techj00000000000000000000000000000000000")
	mkChar(cur, judy, "Judy")
	// A user calling GrantTechnique directly must abort: only the sects
	// realm may call it. (The positive path is covered end to end in the
	// world realm's integration test, TestSectGrantAndOath.)
	testing.SetOriginCaller(judy)
	aborted := revive(func() {
		GrantTechnique(cross(cur), judy, "azure-dragon", 1)
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for GrantTechnique, got %#v", aborted)
	}
	aborted = revive(func() {
		GrantTechnique(cross(cur), judy, "ninefold-temper", 1)
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for open technique too, got %#v", aborted)
	}
	if GetLevel(judy, "azure-dragon") != 0 || GetLevel(judy, "ninefold-temper") != 0 {
		t.Errorf("expected no techniques granted after rejected calls")
	}
}

func TestReads(cur realm, t *testing.T) {
	karl := address("g1techk00000000000000000000000000000000000")
	mkChar(cur, karl, "Karl")
	learnOnce(cur, karl, "silent-mountain")

	tech, ok := GetTechnique("void-step")
	if !ok {
		t.Errorf("expected GetTechnique(void-step) to succeed")
	}
	if tech.Name != "Void Step" || tech.Prereq != "ninefold-temper" || tech.MinStage != types.StageQiGathering {
		t.Errorf("unexpected void-step record: %+v", tech)
	}
	if _, ok := GetTechnique("nope"); ok {
		t.Errorf("expected GetTechnique(nope) to fail")
	}
	if _, ok := rules.GetTechnique("celestial-flame"); !ok {
		t.Errorf("expected celestial-flame in the library")
	}
	all := ListTechniques()
	if len(all) != 6 {
		t.Errorf("expected 6 techniques in the library, got %d", len(all))
	}
	ghost := address("g1techz00000000000000000000000000000000000")
	if GetLevel(ghost, "silent-mountain") != 0 {
		t.Errorf("expected level 0 for an unknown address")
	}
	// LearnedList must return a copy: mutating it must not touch state.
	mine := LearnedList(karl)
	mine["silent-mountain"] = 99
	mine["bogus-art"] = 1
	again := LearnedList(karl)
	if again["silent-mountain"] != 1 {
		t.Errorf("LearnedList copy leaked: level is %d, want 1", again["silent-mountain"])
	}
	if _, ok := again["bogus-art"]; ok {
		t.Errorf("LearnedList copy leaked: bogus-art present in state")
	}
}

func TestRegisterSectTechniqueDirectUserRejected(cur realm, t *testing.T) {
	user := address("g1techr00000000000000000000000000000000000")
	mkChar(cur, user, "Reggie")
	// A user calling the registry functions directly must abort: only the
	// sects realm may call them (wrong caller realm, PkgPath "" != sects).
	testing.SetOriginCaller(user)
	aborted := revive(func() {
		RegisterSectTechnique(cross(cur), 1, "azure-dragon")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for RegisterSectTechnique, got %#v", aborted)
	}
	aborted = revive(func() {
		RevokeSectTechnique(cross(cur), 1, "azure-dragon")
	})
	msg, ok = aborted.(string)
	if !ok || !strings.Contains(msg, "unauthorized caller") {
		t.Errorf("expected unauthorized-caller abort for RevokeSectTechnique, got %#v", aborted)
	}
	if IsRegistered(1, "azure-dragon") {
		t.Errorf("expected no registration after rejected direct calls")
	}
}

func TestIsRegisteredDefaults(cur realm, t *testing.T) {
	// Nothing is registered until a sect registers it via the sects
	// realm. Assert on a sect ID no test ever creates (9876) rather
	// than sect 1: another test in this package could register to sect
	// 1 first, and this test must not depend on run order.
	// (Audit F-10, Phase 2 — was order-fragile.)
	if IsRegistered(0, "azure-dragon") || IsRegistered(9876, "azure-dragon") ||
		IsRegistered(9876, "ninefold-temper") {
		t.Errorf("expected empty registry by default")
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Ninefold Body Tempering") || !strings.Contains(home, "Azure Dragon") {
		t.Errorf("home render missing library entries: %q", home)
	}
	lara := address("g1techl00000000000000000000000000000000000")
	mkChar(cur, lara, "Lara")
	empty := Render("player/" + lara.String())
	if !strings.Contains(empty, "No techniques learned yet") {
		t.Errorf("expected empty learned list page, got %q", empty)
	}
	learnOnce(cur, lara, "silent-mountain")
	prof := Render("player/" + lara.String())
	if !strings.Contains(prof, "Silent Mountain Meditation") || !strings.Contains(prof, "level 1/5") {
		t.Errorf("player render missing learned technique: %q", prof)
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

// TestLearnedCountAndTotalLevels (UP-13/UP-23): the count-only getters
// must agree with the copied LearnedList map.
func TestLearnedCountAndTotalLevels(cur realm, t *testing.T) {
	ivan := address("g1techivan0000000000000000000000000000000")
	mkChar(cur, ivan, "CountIvan")
	if LearnedCount(ivan) != 0 || TotalLevels(ivan) != 0 {
		t.Errorf("expected 0 learned / 0 levels for a fresh character, got %d / %d", LearnedCount(ivan), TotalLevels(ivan))
	}
	learnOnce(cur, ivan, "silent-mountain")
	learnOnce(cur, ivan, "silent-mountain")
	learnOnce(cur, ivan, "ninefold-temper")
	if LearnedCount(ivan) != 2 {
		t.Errorf("expected 2 learned techniques, got %d", LearnedCount(ivan))
	}
	if TotalLevels(ivan) != 3 {
		t.Errorf("expected 3 total levels (2+1), got %d", TotalLevels(ivan))
	}
	mine := LearnedList(ivan)
	if len(mine) != LearnedCount(ivan) {
		t.Errorf("LearnedCount %d disagrees with LearnedList len %d", LearnedCount(ivan), len(mine))
	}
	sum := 0
	for _, lvl := range mine {
		sum += lvl
	}
	if sum != TotalLevels(ivan) {
		t.Errorf("TotalLevels %d disagrees with LearnedList sum %d", TotalLevels(ivan), sum)
	}
}

// TestRenderPlayerPageActionable (UP-21): the learned list shows each
// technique's ID + energy cost + the LearnTechnique command below max
// level, and "max level" at the cap; the empty state links to the library.
func TestRenderPlayerPageActionable(cur realm, t *testing.T) {
	mia := address("g1techmia00000000000000000000000000000000")
	mkChar(cur, mia, "Mia")
	empty := Render("player/" + mia.String())
	if !strings.Contains(empty, "techniques realm home") {
		t.Errorf("expected empty page to link to the library, got %q", empty)
	}
	learnOnce(cur, mia, "silent-mountain")
	prof := Render("player/" + mia.String())
	if !strings.Contains(prof, "(`silent-mountain`)") || !strings.Contains(prof, "5 spirit per level") {
		t.Errorf("expected learned line to show ID + energy cost, got %q", prof)
	}
	if !strings.Contains(prof, "LearnTechnique(\"silent-mountain\")") {
		t.Errorf("expected level-up command, got %q", prof)
	}
	for i := 0; i < 4; i++ {
		learnOnce(cur, mia, "silent-mountain")
	}
	prof = Render("player/" + mia.String())
	if !strings.Contains(prof, "level 5/5") || !strings.Contains(prof, "max level") {
		t.Errorf("expected max-level line, got %q", prof)
	}
	if strings.Contains(prof, "LearnTechnique(\"silent-mountain\")") {
		t.Errorf("expected no level-up command at max level, got %q", prof)
	}
}
