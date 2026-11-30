package world

// Integration tests: end-to-end journeys across ALL realms in one package
// run (world imports every sibling realm). These close the success-path
// gaps the per-realm builders had to defer: real Harvest grants materials,
// real Cultivate funds XP, real Craft mints artifacts, real sects grant
// techniques, real quests complete — no caller simulation anywhere.
//
// State persists across test functions in one run: distinct addresses per
// test, relative assertions only.
import (
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/crafting"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/quests"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/sects"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

func intMkChar(cur realm, addr address, name string) {
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), name)
}

// intCultN cultivates n times starting at height h, stepping 5 blocks
// (the cooldown) per session. Returns the last height used.
func intCultN(cur realm, addr address, n int, h int64) int64 {
	for i := 0; i < n; i++ {
		testing.SetOriginCaller(addr)
		testing.SetHeight(h + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
	return h + int64(n-1)*5
}

// intBreakthrough attempts a breakthrough at height h.
func intBreakthrough(cur realm, addr address, h int64) (bool, string) {
	testing.SetOriginCaller(addr)
	testing.SetHeight(h)
	return cultivation.Breakthrough(cross(cur))
}

// intFindHeight scans forward from `from` for a height whose deterministic
// roll is on the wanted side of `chance` (fail = roll >= chance).
func intFindHeight(addr address, attempts int64, chance int, wantFail bool, from int64) int64 {
	for h := from; h < from+10000; h++ {
		r := rules.BreakthroughRoll(h, addr, attempts)
		if wantFail && r >= chance {
			return h
		}
		if !wantFail && r < chance {
			return h
		}
	}
	return -1
}

// TestHarvestCraftQuestChain plays the core loop end to end:
// harvest -> quest (first steps) -> breakthrough -> harvest -> craft ->
// quest (craftsman's proof). No caller simulation: every step is a real
// user call into a real realm.
func TestHarvestCraftQuestChain(cur realm, t *testing.T) {
	inta := address("g1inta000000000000000000000000000000000000")
	intMkChar(cur, inta, "Inta")
	testing.SetHeight(1000)

	// Harvest azure-river: starter 2 herbs + 2 = 4.
	testing.SetOriginCaller(inta)
	Harvest(cross(cur), "azure-river")
	if got := players.GetMaterial(inta, "spirit_herb"); got != 4 {
		t.Errorf("expected 4 spirit herbs after harvest, got %d", got)
	}

	// First Steps quest (hold >= 3 herbs): +50 XP, rep +2.
	testing.SetOriginCaller(inta)
	msg := quests.CompleteQuest(cross(cur), "first-steps")
	if !quests.IsCompleted(inta, "first-steps") {
		t.Errorf("expected first-steps completed, msg %q", msg)
	}
	if p := players.GetPlayer(inta); p.XP != 50 || p.Reputation != 2 {
		t.Errorf("expected XP 50 rep 2 after first-steps, got %+v", p)
	}

	// Double-claim must abort and change nothing.
	aborted := revive(func() {
		quests.CompleteQuest(cross(cur), "first-steps")
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "already completed") {
		t.Errorf("expected already-completed abort, got %#v", aborted)
	}
	if p := players.GetPlayer(inta); p.XP != 50 {
		t.Errorf("expected XP unchanged at 50 after double-claim, got %d", p.XP)
	}

	// Breakthrough to Body Tempering (50 XP, 20 spirit, 100% chance).
	ok, msg := intBreakthrough(cur, inta, 1100)
	if !ok {
		t.Errorf("expected first breakthrough to succeed, got %q", msg)
	}
	if p := players.GetPlayer(inta); p.Stage != types.StageBodyTempering || p.XP != 0 || p.Spirit != 60 {
		t.Errorf("expected stage 1, XP 0, spirit 60 after breakthrough, got %+v", p)
	}

	// Harvest a spirit stone at Forgotten Mountain (stage >= 1).
	testing.SetOriginCaller(inta)
	testing.SetHeight(1200)
	Harvest(cross(cur), "forgotten-mountain")
	if got := players.GetMaterial(inta, "spirit_stone"); got != 1 {
		t.Errorf("expected 1 spirit stone after harvest, got %d", got)
	}

	// Craft the Ring of Flowing Qi (2 herbs + 1 stone).
	testing.SetOriginCaller(inta)
	id := crafting.Craft(cross(cur), "spirit-ring")
	if players.GetMaterial(inta, "spirit_herb") != 2 || players.GetMaterial(inta, "spirit_stone") != 0 {
		t.Errorf("expected herbs 2 / stone 0 after crafting, got %d / %d",
			players.GetMaterial(inta, "spirit_herb"), players.GetMaterial(inta, "spirit_stone"))
	}
	art, found := artifacts.GetArtifact(id)
	if !found {
		t.Errorf("expected crafted artifact %d to exist", id)
	} else {
		if art.CraftedBy != inta || art.OriginRealm != types.RealmCrafting {
			t.Errorf("bad provenance: %+v", art)
		}
		if art.MaterialOrigin != "Azure River Valley" || !strings.Contains(art.CraftHistory, "spirit_stone") {
			t.Errorf("bad craft history/origin: %+v", art)
		}
		if art.SpiritBonus != 30 || art.Rarity != 2 {
			t.Errorf("expected Epic ring with +30 spirit, got %+v", art)
		}
	}

	// Craftsman's Proof quest (own an artifact you crafted): +200 XP.
	testing.SetOriginCaller(inta)
	msg = quests.CompleteQuest(cross(cur), "craftsmans-proof")
	if !quests.IsCompleted(inta, "craftsmans-proof") {
		t.Errorf("expected craftsmans-proof completed, msg %q", msg)
	}
	if p := players.GetPlayer(inta); p.XP != 200 || p.Reputation != 17 {
		t.Errorf("expected XP 200 rep 17 after craftsmans-proof, got %+v", p)
	}
	if got := quests.CompletedList(inta); len(got) != 2 {
		t.Errorf("expected 2 completed quests, got %v", got)
	}
}

// TestBreakthroughFailureThenSuccess proves the failure branch is reachable
// end to end now that stage-based spirit caps exist: a stage-2 character
// with 400 XP, 90 spirit and a spirit stone fails at a hand-picked height
// (spirit spent, XP kept +5 insight, stone kept, stage unchanged), refills
// spirit, then succeeds at a passing height.
func TestBreakthroughFailureThenSuccess(cur realm, t *testing.T) {
	intb := address("g1intb000000000000000000000000000000000000")
	intMkChar(cur, intb, "Intb")

	// Grind to Qi Gathering: 7 cultivates, breakthrough, 18 cultivates,
	// breakthrough. Ends XP 0, spirit 90, stage 2.
	h := intCultN(cur, intb, 7, 2000)
	ok, msg := intBreakthrough(cur, intb, h+5)
	if !ok {
		t.Fatalf("expected breakthrough 1 to succeed, got %q", msg)
	}
	h = intCultN(cur, intb, 18, h+10)
	ok, msg = intBreakthrough(cur, intb, h+5)
	if !ok {
		t.Fatalf("expected breakthrough 2 to succeed, got %q", msg)
	}
	p := players.GetPlayer(intb)
	if p.Stage != types.StageQiGathering || p.XP != 0 || p.Spirit != 90 {
		t.Fatalf("setup: expected stage 2 XP 0 spirit 90, got %+v", p)
	}

	// Grind 400 XP (50 cultivates) and harvest a spirit stone.
	h = intCultN(cur, intb, 50, h+10)
	testing.SetOriginCaller(intb)
	testing.SetHeight(h + 5)
	Harvest(cross(cur), "forgotten-mountain")
	p = players.GetPlayer(intb)
	if p.XP != 400 || players.GetMaterial(intb, "spirit_stone") != 1 {
		t.Fatalf("setup: expected XP 400 + 1 spirit stone, got %+v / %d", p, players.GetMaterial(intb, "spirit_stone"))
	}

	// Fail on purpose: chance is 90, attempts so far = 2.
	failH := intFindHeight(intb, 2, 90, true, h+10)
	if failH < 0 {
		t.Fatalf("could not find a failing height")
	}
	ok, msg = intBreakthrough(cur, intb, failH)
	if ok {
		t.Errorf("expected breakthrough to FAIL at height %d, got success %q", failH, msg)
	}
	p = players.GetPlayer(intb)
	if p.Stage != types.StageQiGathering || p.XP != 405 || p.Spirit != 10 || p.FailedBreakthroughs != 1 {
		t.Errorf("expected failed attempt to spend spirit only (stage 2, XP 405, spirit 10, 1 failed), got %+v", p)
	}
	if players.GetMaterial(intb, "spirit_stone") != 1 {
		t.Errorf("expected spirit stone kept after failed breakthrough")
	}

	// Refill spirit (14 cultivates: 10 -> 80) and succeed.
	h = intCultN(cur, intb, 14, failH+5)
	passH := intFindHeight(intb, 3, 90, false, h+5)
	if passH < 0 {
		t.Fatalf("could not find a passing height")
	}
	ok, msg = intBreakthrough(cur, intb, passH)
	if !ok {
		t.Errorf("expected breakthrough to SUCCEED at height %d, got %q", passH, msg)
	}
	p = players.GetPlayer(intb)
	if p.Stage != types.StageFoundation || p.Breakthroughs != 3 || p.FailedBreakthroughs != 1 {
		t.Errorf("expected stage 3 with 3 successes / 1 failure, got %+v", p)
	}
	if p.XP != 117 || p.Spirit != 160 || players.GetMaterial(intb, "spirit_stone") != 0 {
		t.Errorf("expected XP 117 spirit 160 (restored) stone 0 after success, got %+v / %d", p, players.GetMaterial(intb, "spirit_stone"))
	}
}

// TestSectGrantAndOath plays the sect loop end to end: found a sect (100
// XP), a member joins, the leader grants the sect-bound Azure Dragon Sword
// Art through the real sects -> techniques cross-realm call, and the member
// completes the Sect Oath quest, which records a Sect Legacy achievement.
func TestSectGrantAndOath(cur realm, t *testing.T) {
	leader := address("g1ints000000000000000000000000000000000000")
	member := address("g1intm000000000000000000000000000000000000")
	outsider := address("g1into000000000000000000000000000000000000")
	intMkChar(cur, leader, "Ints")
	intMkChar(cur, member, "Intm")
	intMkChar(cur, outsider, "Into")

	// Founder grinds 104 XP and creates the first sect (ID 1).
	intCultN(cur, leader, 13, 5000)
	testing.SetOriginCaller(leader)
	sectID := sects.CreateSect(cross(cur), "Azure Sect", "Rise together")
	if sectID != 1 {
		t.Fatalf("expected first sect to have ID 1, got %d", sectID)
	}
	if p := players.GetPlayer(leader); p.XP != 4 || p.SectID != 1 {
		t.Errorf("expected leader XP 4 sect 1 after founding, got %+v", p)
	}

	// Register the sect-bound technique to this sect first: under the
	// per-sect registry (Phase 2), grants without registration abort.
	testing.SetOriginCaller(leader)
	sects.RegisterSectTechnique(cross(cur), "azure-dragon")
	if !techniques.IsRegistered(1, "azure-dragon") {
		t.Fatalf("expected azure-dragon registered to sect 1")
	}

	// Member joins.
	testing.SetOriginCaller(member)
	sects.JoinSect(cross(cur), 1)
	if p := players.GetPlayer(member); p.SectID != 1 {
		t.Errorf("expected member sect 1, got %+v", p)
	}

	// Leader grants the sect-bound technique to the member (integration #2).
	testing.SetOriginCaller(leader)
	sects.GrantSectTechnique(cross(cur), member, "azure-dragon")
	if lvl := techniques.GetLevel(member, "azure-dragon"); lvl != 1 {
		t.Errorf("expected azure-dragon level 1 after sect grant, got %d", lvl)
	}

	// Granting to a non-member must abort; granting an open technique
	// through the sect path must abort (not sect-bound).
	aborted := revive(func() {
		sects.GrantSectTechnique(cross(cur), outsider, "azure-dragon")
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "not a member") {
		t.Errorf("expected not-a-member abort, got %#v", aborted)
	}
	aborted = revive(func() {
		sects.GrantSectTechnique(cross(cur), member, "ninefold-temper")
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "not a sect technique") {
		t.Errorf("expected not-a-sect-technique abort, got %#v", aborted)
	}

	// Member completes the Sect Oath quest; the sect legacy records it.
	testing.SetOriginCaller(member)
	msg := quests.CompleteQuest(cross(cur), "sect-oath")
	if !quests.IsCompleted(member, "sect-oath") {
		t.Errorf("expected sect-oath completed, msg %q", msg)
	}
	s, found := sects.GetSect(1)
	if !found {
		t.Fatalf("expected sect 1 to exist")
	}
	hasOath := false
	for _, a := range s.Achievements {
		if a == "Oathsworn" {
			hasOath = true
		}
	}
	if !hasOath || s.AchievementCount < 1 {
		t.Errorf("expected Oathsworn achievement in sect legacy, got %+v", s)
	}
}
