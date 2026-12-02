package quests

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/crafting"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

// NOTE on coverage: the full quest SUCCESS path is DEFERRED to integration
// testing. A fresh character holds only 2 spirit_herb (first-steps needs
// 3) and the extra herb comes only from the world realm's Harvest, which
// no test in this package can invoke. Likewise the double-claim rejection
// needs a completed quest first, and craftsmans-proof / sect-oath /
// ashen-guardian successes need artifacts, a sect, or a higher stage.
// These tests cover every abort path reachable from a fresh character,
// plus the quest reads and rendering. Nothing is faked to force a success.
//
// ADDENDUM (Ashen Guardian combat): the ashen-guardian success path IS
// covered below, in this package. Reaching Qi Gathering needs only real
// cultivation (7 cultivates + breakthrough, 18 cultivates +
// breakthrough — no materials), and the fight's deterministic roll is
// picked by scanning heights in-test. Materials for the power-formula
// test are provisioned with testing.SetRealm (world-realm provisioning
// only, mirroring crafting_test.gno); the crafts and fights under test
// still run the real cross-realm paths.

func TestFirstStepsUnmetRequirement(cur realm, t *testing.T) {
	alice := address("g1alice00000000000000000000000000000000000")
	testing.SetOriginCaller(alice)
	players.CreateCharacter(cross(cur), "Alice")
	// Fresh character holds exactly 2 starter spirit herbs; 3 are needed.
	if players.GetMaterial(alice, "spirit_herb") != 2 {
		t.Errorf("expected 2 starter spirit herbs, got %d", players.GetMaterial(alice, "spirit_herb"))
	}
	before := CompletedList(alice)
	aborted := revive(func() {
		CompleteQuest(cross(cur), "first-steps")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "at least 3 spirit herbs") {
		t.Errorf("expected unmet-requirement abort, got %#v", aborted)
	}
	if IsCompleted(alice, "first-steps") {
		t.Errorf("expected first-steps NOT marked complete after failed attempt")
	}
	if len(CompletedList(alice)) != len(before) {
		t.Errorf("expected no completions after failed attempt")
	}
	// No rewards were granted: XP and reputation unchanged.
	if players.GetPlayer(alice).XP != 0 {
		t.Errorf("expected XP unchanged at 0 after failed quest, got %d", players.GetPlayer(alice).XP)
	}
	if players.GetPlayer(alice).Reputation != 0 {
		t.Errorf("expected reputation unchanged at 0 after failed quest, got %d", players.GetPlayer(alice).Reputation)
	}
}

func TestSectOathSectless(cur realm, t *testing.T) {
	bob := address("g1bob0000000000000000000000000000000000000")
	testing.SetOriginCaller(bob)
	players.CreateCharacter(cross(cur), "Bob")
	aborted := revive(func() {
		CompleteQuest(cross(cur), "sect-oath")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires sect membership") {
		t.Errorf("expected sect-membership abort, got %#v", aborted)
	}
	if IsCompleted(bob, "sect-oath") {
		t.Errorf("expected sect-oath NOT marked complete after failed attempt")
	}
}

func TestAshenGuardianStageGate(cur realm, t *testing.T) {
	carol := address("g1carol00000000000000000000000000000000000")
	testing.SetOriginCaller(carol)
	players.CreateCharacter(cross(cur), "Carol")
	aborted := revive(func() {
		CompleteQuest(cross(cur), "ashen-guardian")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires Qi Gathering stage") {
		t.Errorf("expected stage-gate abort, got %#v", aborted)
	}
	if IsCompleted(carol, "ashen-guardian") {
		t.Errorf("expected ashen-guardian NOT marked complete after failed attempt")
	}
	// Spirit was not spent by the failed attempt (starter 50).
	if players.GetPlayer(carol).Spirit != 50 {
		t.Errorf("expected spirit unchanged at 50 after failed quest, got %d", players.GetPlayer(carol).Spirit)
	}
}

func TestCraftsmansProofUnmet(cur realm, t *testing.T) {
	dave := address("g1dave000000000000000000000000000000000000")
	testing.SetOriginCaller(dave)
	players.CreateCharacter(cross(cur), "Dave")
	aborted := revive(func() {
		CompleteQuest(cross(cur), "craftsmans-proof")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires an artifact you crafted") {
		t.Errorf("expected crafted-artifact abort, got %#v", aborted)
	}
	if IsCompleted(dave, "craftsmans-proof") {
		t.Errorf("expected craftsmans-proof NOT marked complete after failed attempt")
	}
}

func TestCraftsmansProofAfterTransferAway(cur realm, t *testing.T) {
	// RT-02: the requirement is ever-crafted ("Forge any artifact with
	// your own hands"), not current ownership. Craft an Ember Blade,
	// transfer it away, then CompleteQuest must still succeed — the
	// player owns 0 artifacts but PlayerHasCrafted stays true.
	smith := address("g1rtsmith00000000000000000000000000000000")
	testing.SetOriginCaller(smith)
	players.CreateCharacter(cross(cur), "RtSmith")
	// Ember Blade needs 3 iron ore (1 starter + 2 provisioned).
	guardianGrant(cur, smith, "iron_ore", 2)
	testing.SetOriginCaller(smith)
	bladeID := crafting.Craft(cross(cur), "ember-blade")
	if !artifacts.PlayerHasCrafted(smith) {
		t.Fatalf("setup: expected PlayerHasCrafted after crafting")
	}
	other := address("g1rtother00000000000000000000000000000000")
	testing.SetOriginCaller(smith)
	artifacts.Transfer(cross(cur), bladeID, other)
	if len(artifacts.ListByOwner(smith)) != 0 {
		t.Errorf("setup: expected 0 owned artifacts after transfer, got %d", len(artifacts.ListByOwner(smith)))
	}
	if !artifacts.PlayerHasCrafted(smith) {
		t.Errorf("setup: expected PlayerHasCrafted to stay true after transfer")
	}
	testing.SetOriginCaller(smith)
	msg := CompleteQuest(cross(cur), "craftsmans-proof")
	if !IsCompleted(smith, "craftsmans-proof") {
		t.Errorf("expected craftsmans-proof completed after transfer-away, msg %q", msg)
	}
	p := players.GetPlayer(smith)
	if p.XP != 200 || p.Reputation != 15 {
		t.Errorf("expected XP 200 rep 15 after craftsmans-proof, got %+v", p)
	}
	if p.Spirit != 50 {
		t.Errorf("expected spirit 50 (capped at MaxSpirit) after craftsmans-proof, got %d", p.Spirit)
	}
}

func TestCraftsmansProofUsesCraftCount(cur realm, t *testing.T) {
	// UP-04: the requirement reads crafting.CraftCount, not a scan of
	// every artifact. A fresh character has count 0 and cannot
	// complete; one craft sets it to 1; transferring the artifact away
	// leaves the count at 1, so the quest still completes (ever-crafted
	// semantics, as in TestCraftsmansProofAfterTransferAway).
	smith := address("g1up04smith0000000000000000000000000000000")
	testing.SetOriginCaller(smith)
	players.CreateCharacter(cross(cur), "UpSmith")
	if crafting.CraftCount(smith) != 0 {
		t.Errorf("expected CraftCount 0 before crafting, got %d", crafting.CraftCount(smith))
	}
	aborted := revive(func() {
		CompleteQuest(cross(cur), "craftsmans-proof")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "requires an artifact you crafted") {
		t.Errorf("expected crafted-artifact abort, got %#v", aborted)
	}
	// Ember Blade needs 3 iron ore (1 starter + 2 provisioned).
	guardianGrant(cur, smith, "iron_ore", 2)
	testing.SetOriginCaller(smith)
	bladeID := crafting.Craft(cross(cur), "ember-blade")
	if crafting.CraftCount(smith) != 1 {
		t.Errorf("expected CraftCount 1 after one craft, got %d", crafting.CraftCount(smith))
	}
	other := address("g1up04other0000000000000000000000000000000")
	testing.SetOriginCaller(smith)
	artifacts.Transfer(cross(cur), bladeID, other)
	if crafting.CraftCount(smith) != 1 {
		t.Errorf("expected CraftCount to stay 1 after transfer-away, got %d", crafting.CraftCount(smith))
	}
	if len(artifacts.ListByOwner(smith)) != 0 {
		t.Errorf("expected 0 owned artifacts after transfer")
	}
	testing.SetOriginCaller(smith)
	CompleteQuest(cross(cur), "craftsmans-proof")
	if !IsCompleted(smith, "craftsmans-proof") {
		t.Errorf("expected craftsmans-proof completed via CraftCount")
	}
}

func TestUnknownQuest(cur realm, t *testing.T) {
	erin := address("g1erin000000000000000000000000000000000000")
	testing.SetOriginCaller(erin)
	players.CreateCharacter(cross(cur), "Erin")
	aborted := revive(func() {
		CompleteQuest(cross(cur), "no-such-quest")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unknown quest") {
		t.Errorf("expected unknown-quest abort, got %#v", aborted)
	}
}

func TestCompleteQuestNoCharacter(cur realm, t *testing.T) {
	frank := address("g1frank00000000000000000000000000000000000")
	testing.SetOriginCaller(frank)
	aborted := revive(func() {
		CompleteQuest(cross(cur), "first-steps")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}
}

func TestQuestReads(cur realm, t *testing.T) {
	grace := address("g1grace00000000000000000000000000000000000")
	if IsCompleted(grace, "first-steps") {
		t.Errorf("expected first-steps incomplete for fresh address")
	}
	if len(CompletedList(grace)) != 0 {
		t.Errorf("expected empty completed list for fresh address, got %v", CompletedList(grace))
	}
	q, ok := GetQuest("first-steps")
	if !ok {
		t.Errorf("expected first-steps quest definition to exist")
	}
	if q.RewardXP != 50 || q.RewardSpirit != 20 || q.RewardReputation != 2 {
		t.Errorf("unexpected first-steps rewards: %+v", q)
	}
	if _, ok := GetQuest("no-such-quest"); ok {
		t.Errorf("expected unknown quest lookup to fail")
	}
	if len(ListQuests()) != 4 {
		t.Errorf("expected 4 quests, got %d", len(ListQuests()))
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Quests") {
		t.Errorf("home render missing title: %q", home)
	}
	if !strings.Contains(home, "First Steps") {
		t.Errorf("home render missing First Steps quest: %q", home)
	}
	if !strings.Contains(home, "Ashen Guardian") {
		t.Errorf("home render missing Ashen Guardian quest: %q", home)
	}
	heidi := address("g1heidi00000000000000000000000000000000000")
	testing.SetOriginCaller(heidi)
	players.CreateCharacter(cross(cur), "Heidi")
	status := Render("player/" + heidi.String())
	if !strings.Contains(status, "Quest Status") {
		t.Errorf("player render missing status title: %q", status)
	}
	if !strings.Contains(status, "[ ]") {
		t.Errorf("player render should show incomplete quests: %q", status)
	}
	if strings.Contains(status, "[x]") {
		t.Errorf("player render should show no completed quests yet: %q", status)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
}

// --- Ashen Guardian combat tests ---
//
// Setup note: reaching Qi Gathering needs real cultivation (no caller
// simulation): 7 cultivates + breakthrough, then 18 cultivates +
// breakthrough. A stage-2 character ends at XP 0, spirit 90, HP 150,
// holding the 2 starter spirit herbs. Heights are per-test bases;
// package state persists across tests, so every test uses a distinct
// address and asserts relative changes.

// guardianCultN cultivates n times starting at height h, stepping 5
// blocks (the cooldown) per session. Returns the last height used.
func guardianCultN(cur realm, addr address, n int, h int64) int64 {
	for i := 0; i < n; i++ {
		testing.SetOriginCaller(addr)
		testing.SetHeight(h + int64(i)*5)
		cultivation.Cultivate(cross(cur))
	}
	return h + int64(n-1)*5
}

// guardianToQiGathering grinds a character to Qi Gathering with real
// cultivation calls (both early breakthroughs are 100% chance) and
// returns the height of the second breakthrough.
func guardianToQiGathering(cur realm, t *testing.T, addr address, h0 int64) int64 {
	h := guardianCultN(cur, addr, 7, h0)
	testing.SetOriginCaller(addr)
	testing.SetHeight(h + 5)
	if ok, msg := cultivation.Breakthrough(cross(cur)); !ok {
		t.Fatalf("setup: breakthrough 1 failed: %q", msg)
	}
	h = guardianCultN(cur, addr, 18, h+10)
	testing.SetOriginCaller(addr)
	testing.SetHeight(h + 5)
	if ok, msg := cultivation.Breakthrough(cross(cur)); !ok {
		t.Fatalf("setup: breakthrough 2 failed: %q", msg)
	}
	p := players.GetPlayer(addr)
	if p.Stage != types.StageQiGathering || p.XP != 0 || p.Spirit != 90 || p.HP != 150 {
		t.Fatalf("setup: expected stage 2 XP 0 spirit 90 HP 150, got %+v", p)
	}
	return h + 5
}

// guardianFindHeight scans forward from `from` for a height whose
// deterministic roll wins (roll < chance) or loses (roll >= chance) for
// the given guardian attempt count.
func guardianFindHeight(addr address, attempts int64, chance int, wantWin bool, from int64) int64 {
	for h := from; h < from+10000; h++ {
		r := rules.BreakthroughRoll(h, addr, attempts)
		if wantWin && r < chance {
			return h
		}
		if !wantWin && r >= chance {
			return h
		}
	}
	return -1
}

// guardianFight fights the guardian as addr at height h.
func guardianFight(cur realm, addr address, h int64) (bool, string) {
	testing.SetOriginCaller(addr)
	testing.SetHeight(h)
	return FightGuardian(cross(cur))
}

// guardianGrant provisions amt of matID to addr as if it came from the
// world realm (Harvest). Provisioning only; the craft or fight under
// test still runs the real cross-realm path.
func guardianGrant(cur realm, to address, matID string, amt int64) {
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	players.AddMaterial(cross(cur), to, matID, amt)
	testing.SetOriginCaller(to)
}

func TestGuardianChancePure(cur realm, t *testing.T) {
	cases := []struct {
		power int64
		want  int
	}{
		{0, 10}, {40, 10}, {90, 10}, {115, 25}, {120, 30}, {121, 31},
		{150, 60}, {180, 90}, {200, 90}, {1000, 90},
	}
	for _, c := range cases {
		if got := rules.GuardianChance(c.power); got != c.want {
			t.Errorf("GuardianChance(%d): expected %d%%, got %d%%", c.power, c.want, got)
		}
	}
	if rules.GuardianPower != 120 || rules.GuardianCooldownBlocks != 15 ||
		rules.GuardianSpiritCost != 30 || rules.GuardianHerbCost != 1 {
		t.Errorf("guardian constants changed: power %d cooldown %d spirit %d herb %d",
			rules.GuardianPower, rules.GuardianCooldownBlocks, rules.GuardianSpiritCost, rules.GuardianHerbCost)
	}
	// No character: power 0, chance floored at 10, no record.
	ghost := address("g1gghost0000000000000000000000000000000000")
	if GuardianPower(ghost) != 0 || WinChance(ghost) != 10 {
		t.Errorf("expected power 0 / chance 10 for unknown address, got %d / %d", GuardianPower(ghost), WinChance(ghost))
	}
	if _, fought := GetGuardianRecord(ghost); fought {
		t.Errorf("expected no guardian record for unknown address")
	}
}

func TestGuardianPowerFormula(cur realm, t *testing.T) {
	pow := address("g1gpow000000000000000000000000000000000000")
	testing.SetOriginCaller(pow)
	players.CreateCharacter(cross(cur), "Gpow")
	if got := GuardianPower(pow); got != 0 {
		t.Errorf("expected power 0 at Mortal (stage 0), got %d", got)
	}
	guardianToQiGathering(cur, t, pow, 100000)
	if got := GuardianPower(pow); got != 40 {
		t.Errorf("expected base power 40 at Qi Gathering, got %d", got)
	}
	if got := WinChance(pow); got != 10 {
		t.Errorf("expected win chance 10%% at power 40, got %d%%", got)
	}
	// Technique levels: silent-mountain to level 5 (+50 power).
	for i := 0; i < 5; i++ {
		testing.SetOriginCaller(pow)
		techniques.LearnTechnique(cross(cur), "silent-mountain")
	}
	if lvl := techniques.GetLevel(pow, "silent-mountain"); lvl != 5 {
		t.Fatalf("expected silent-mountain level 5, got %d", lvl)
	}
	if got := GuardianPower(pow); got != 90 {
		t.Errorf("expected power 90 with 5 technique levels, got %d", got)
	}
	// Equipped artifact power: provision 2 iron ore, craft + equip the
	// Ember Blade (+25 power).
	guardianGrant(cur, pow, "iron_ore", 2)
	testing.SetOriginCaller(pow)
	bladeID := crafting.Craft(cross(cur), "ember-blade")
	testing.SetOriginCaller(pow)
	artifacts.Equip(cross(cur), bladeID)
	if got := GuardianPower(pow); got != 115 {
		t.Errorf("expected power 115 with equipped blade, got %d", got)
	}
	if got := WinChance(pow); got != 25 {
		t.Errorf("expected win chance 25%% at power 115, got %d%%", got)
	}
	// Equipped spirit bonus: provision a stone, craft + equip the Ring of
	// Flowing Qi (+30 spirit bonus / 5 = +6 power).
	guardianGrant(cur, pow, "spirit_stone", 1)
	testing.SetOriginCaller(pow)
	ringID := crafting.Craft(cross(cur), "spirit-ring")
	testing.SetOriginCaller(pow)
	artifacts.Equip(cross(cur), ringID)
	if got := GuardianPower(pow); got != 121 {
		t.Errorf("expected power 121 with blade + ring, got %d", got)
	}
	if got := WinChance(pow); got != 31 {
		t.Errorf("expected win chance 31%% at power 121, got %d%%", got)
	}
	// The blade must still be equipped (different category from the ring).
	if art, ok := artifacts.GetArtifact(bladeID); !ok || !art.Equipped {
		t.Errorf("expected blade to stay equipped alongside the ring")
	}
	if _, fought := GetGuardianRecord(pow); fought {
		t.Errorf("expected no guardian record before any fight")
	}
}

func TestFightGuardianVictory(cur realm, t *testing.T) {
	win := address("g1gwin000000000000000000000000000000000000")
	testing.SetOriginCaller(win)
	players.CreateCharacter(cross(cur), "Gwin")
	h := guardianToQiGathering(cur, t, win, 200000)
	// Base power 40 -> 10% chance. Scan for a winning height (attempt 1).
	winH := guardianFindHeight(win, 1, 10, true, h+5)
	if winH < 0 {
		t.Fatalf("could not find a winning height")
	}
	won, msg := guardianFight(cur, win, winH)
	if !won {
		t.Errorf("expected victory at height %d, got defeat: %q", winH, msg)
	}
	if !strings.Contains(msg, "Victory") {
		t.Errorf("expected victory message, got %q", msg)
	}
	p := players.GetPlayer(win)
	if p.XP != 150 || p.Spirit != 60 || p.Reputation != 10 || p.HP != 150 {
		t.Errorf("expected XP 150 spirit 60 rep 10 HP 150 after victory, got %+v", p)
	}
	if players.GetMaterial(win, "spirit_herb") != 1 {
		t.Errorf("expected 1 spirit herb left after victory, got %d", players.GetMaterial(win, "spirit_herb"))
	}
	if players.GetMaterial(win, "spirit_stone") != 1 {
		t.Errorf("expected 1 spirit stone reward after victory, got %d", players.GetMaterial(win, "spirit_stone"))
	}
	if !IsCompleted(win, "ashen-guardian") {
		t.Errorf("expected ashen-guardian completed after victory")
	}
	rec, fought := GetGuardianRecord(win)
	if !fought {
		t.Fatalf("expected guardian record after victory")
	}
	if rec.Attempts != 1 || rec.Victories != 1 || rec.Defeats != 0 ||
		rec.LastOutcome != "victory" || rec.BestPower != 40 || rec.LastAttemptHeight != winH {
		t.Errorf("unexpected guardian record after victory: %+v", rec)
	}
	status := Render("player/" + win.String())
	if !strings.Contains(status, "Victories: 1") || !strings.Contains(status, "win chance 10%") {
		t.Errorf("player render missing guardian victory status: %q", status)
	}
	// Double victory: fighting again and claiming the quest must both
	// abort, and the reward must not be granted twice.
	aborted := revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "already defeated") {
		t.Errorf("expected already-defeated abort on second fight, got %#v", aborted)
	}
	aborted = revive(func() {
		CompleteQuest(cross(cur), "ashen-guardian")
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "already completed") {
		t.Errorf("expected already-completed abort on second claim, got %#v", aborted)
	}
	if p := players.GetPlayer(win); p.XP != 150 {
		t.Errorf("expected XP unchanged at 150 after double-claim attempts, got %d", p.XP)
	}
}

func TestFightGuardianDefeatAndCooldown(cur realm, t *testing.T) {
	loss := address("g1gloss00000000000000000000000000000000000")
	testing.SetOriginCaller(loss)
	players.CreateCharacter(cross(cur), "Gloss")
	h := guardianToQiGathering(cur, t, loss, 300000)
	loseH := guardianFindHeight(loss, 1, 10, false, h+5)
	if loseH < 0 {
		t.Fatalf("could not find a losing height")
	}
	won, msg := guardianFight(cur, loss, loseH)
	if won {
		t.Errorf("expected defeat at height %d, got victory: %q", loseH, msg)
	}
	if !strings.Contains(msg, "Defeat") {
		t.Errorf("expected defeat message, got %q", msg)
	}
	// Exact deltas: 30 spirit + 1 herb spent, 20 HP lost, nothing granted.
	p := players.GetPlayer(loss)
	if p.XP != 0 || p.Spirit != 60 || p.Reputation != 0 || p.HP != 130 {
		t.Errorf("expected XP 0 spirit 60 rep 0 HP 130 after defeat, got %+v", p)
	}
	if players.GetMaterial(loss, "spirit_herb") != 1 || players.GetMaterial(loss, "spirit_stone") != 0 {
		t.Errorf("expected herbs 1 / stone 0 after defeat, got %d / %d",
			players.GetMaterial(loss, "spirit_herb"), players.GetMaterial(loss, "spirit_stone"))
	}
	if IsCompleted(loss, "ashen-guardian") {
		t.Errorf("expected ashen-guardian NOT completed after defeat")
	}
	rec, fought := GetGuardianRecord(loss)
	if !fought || rec.Attempts != 1 || rec.Victories != 0 || rec.Defeats != 1 ||
		rec.LastOutcome != "defeat" || rec.BestPower != 40 || rec.LastAttemptHeight != loseH {
		t.Errorf("unexpected guardian record after defeat: %+v (fought %v)", rec, fought)
	}
	// Retry inside the 15-block cooldown must abort and change nothing.
	aborted := revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "recovering") {
		t.Errorf("expected cooldown abort, got %#v", aborted)
	}
	if rec2, _ := GetGuardianRecord(loss); rec2.Attempts != 1 {
		t.Errorf("expected attempts unchanged at 1 after cooldown rejection, got %d", rec2.Attempts)
	}
	if players.GetPlayer(loss).Spirit != 60 || players.GetMaterial(loss, "spirit_herb") != 1 {
		t.Errorf("expected no costs spent by cooldown rejection")
	}
	// Retry after the cooldown is allowed (second defeat, attempts = 2).
	loseH2 := guardianFindHeight(loss, 2, 10, false, loseH+15)
	if loseH2 < 0 {
		t.Fatalf("could not find a second losing height")
	}
	won, _ = guardianFight(cur, loss, loseH2)
	if won {
		t.Errorf("expected second fight to be a defeat at height %d", loseH2)
	}
	p = players.GetPlayer(loss)
	if p.Spirit != 30 || p.HP != 110 {
		t.Errorf("expected spirit 30 HP 110 after second defeat, got %+v", p)
	}
	if players.GetMaterial(loss, "spirit_herb") != 0 {
		t.Errorf("expected 0 spirit herbs after second defeat, got %d", players.GetMaterial(loss, "spirit_herb"))
	}
	if rec3, _ := GetGuardianRecord(loss); rec3.Attempts != 2 || rec3.Defeats != 2 {
		t.Errorf("expected 2 attempts / 2 defeats, got %+v", rec3)
	}
	// Third attempt: no herbs left — the herb gate fires before the
	// cooldown gate, and nothing is spent.
	aborted = revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "spirit herb") {
		t.Errorf("expected spirit-herb abort, got %#v", aborted)
	}
	if rec4, _ := GetGuardianRecord(loss); rec4.Attempts != 2 {
		t.Errorf("expected attempts unchanged at 2 after herb rejection, got %d", rec4.Attempts)
	}
}

func TestFightGuardianInsufficientResources(cur realm, t *testing.T) {
	// No character at all.
	ghost := address("g1gghost0000000000000000000000000000000000")
	testing.SetOriginCaller(ghost)
	aborted := revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}

	// Stage too low: a fresh Mortal holds full starter spirit/herbs, so
	// the stage gate must fire first and persist nothing.
	low := address("g1glow000000000000000000000000000000000000")
	testing.SetOriginCaller(low)
	players.CreateCharacter(cross(cur), "Glow")
	aborted = revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "Qi Gathering") {
		t.Errorf("expected stage-gate abort, got %#v", aborted)
	}
	if _, fought := GetGuardianRecord(low); fought {
		t.Errorf("expected no guardian record after stage rejection")
	}
	if p := players.GetPlayer(low); p.Spirit != 50 || players.GetMaterial(low, "spirit_herb") != 2 {
		t.Errorf("expected no costs spent by stage rejection, got %+v / herbs %d", p, players.GetMaterial(low, "spirit_herb"))
	}

	// Low spirit: reach Qi Gathering, then drain spirit to 10 by learning
	// techniques (ninefold-temper x3, void-step x2).
	drain := address("g1gdrain00000000000000000000000000000000000")
	testing.SetOriginCaller(drain)
	players.CreateCharacter(cross(cur), "Gdrain")
	guardianToQiGathering(cur, t, drain, 400000)
	for i := 0; i < 3; i++ {
		testing.SetOriginCaller(drain)
		techniques.LearnTechnique(cross(cur), "ninefold-temper")
	}
	for i := 0; i < 2; i++ {
		testing.SetOriginCaller(drain)
		techniques.LearnTechnique(cross(cur), "void-step")
	}
	if p := players.GetPlayer(drain); p.Spirit != 10 {
		t.Fatalf("setup: expected spirit 10 after draining, got %+v", p)
	}
	testing.SetOriginCaller(drain)
	aborted = revive(func() {
		FightGuardian(cross(cur))
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "at least 30 spirit") {
		t.Errorf("expected low-spirit abort, got %#v", aborted)
	}
	if _, fought := GetGuardianRecord(drain); fought {
		t.Errorf("expected no guardian record after spirit rejection")
	}
	if players.GetMaterial(drain, "spirit_herb") != 2 {
		t.Errorf("expected herbs untouched by spirit rejection")
	}
	// Claiming the quest without a victory is not a shortcut either.
	aborted = revive(func() {
		CompleteQuest(cross(cur), "ashen-guardian")
	})
	if m, ok := aborted.(string); !ok || !strings.Contains(m, "defeating the guardian") {
		t.Errorf("expected defeat-the-guardian abort from CompleteQuest, got %#v", aborted)
	}
	if IsCompleted(drain, "ashen-guardian") {
		t.Errorf("expected ashen-guardian NOT completed without a victory")
	}
}

// TestRenderGuardianInstructions (UP-07): the quest list must tell the
// player to call FightGuardian for the Ashen Guardian (victory
// auto-completes it) and CompleteQuest for the other three — never
// CompleteQuest("ashen-guardian"), which can only panic.
func TestRenderGuardianInstructions(cur realm, t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "Complete with: `FightGuardian()`") {
		t.Errorf("quest list must direct ashen-guardian to FightGuardian: %q", home)
	}
	if strings.Contains(home, `CompleteQuest("ashen-guardian")`) {
		t.Errorf("quest list must never direct ashen-guardian to CompleteQuest: %q", home)
	}
	for _, id := range []string{"first-steps", "craftsmans-proof", "sect-oath"} {
		if !strings.Contains(home, "Complete with: `CompleteQuest(\""+id+"\")`") {
			t.Errorf("quest list missing CompleteQuest instruction for %q: %q", id, home)
		}
	}
}

// TestRenderGuardianPowerChanceConsistent (UP-08): the quest status page
// must show the same power and win chance the live getters report — the
// render now computes power once and derives the chance from it, instead
// of calling GuardianPower and WinChance (which recomputes power) in
// each branch.
func TestRenderGuardianPowerChanceConsistent(cur realm, t *testing.T) {
	addr := address("g1gpc0000000000000000000000000000000000000")
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), "Gpc")
	status := Render("player/" + addr.String())
	power := GuardianPower(addr)
	chance := WinChance(addr)
	want := "Combat power " + strconv.FormatInt(power, 10) + " — win chance " + strconv.Itoa(chance) + "%"
	if !strings.Contains(status, want) {
		t.Errorf("status page must show live power/chance %q: %q", want, status)
	}
}

// TestRenderGuardianReadiness (UP-09): after a defeat the quest status
// page must show when the next fight is allowed, against the current
// height — and "ready now" once the 15-block cooldown has passed.
func TestRenderGuardianReadiness(cur realm, t *testing.T) {
	addr := address("g1grd0000000000000000000000000000000000000")
	testing.SetOriginCaller(addr)
	players.CreateCharacter(cross(cur), "Grd")
	h := guardianToQiGathering(cur, t, addr, 300000)
	// Base power 40 -> 10% chance. Find a losing height for attempt 1.
	loseH := guardianFindHeight(addr, 1, 10, false, h+10)
	if loseH < 0 {
		t.Fatalf("could not find a losing height")
	}
	won, _ := guardianFight(cur, addr, loseH)
	if won {
		t.Fatalf("expected a defeat at height %d", loseH)
	}
	// 5 blocks after the defeat, 10 blocks remain (ready at loseH+15).
	testing.SetHeight(loseH + 5)
	status := Render("player/" + addr.String())
	if !strings.Contains(status, "Ready to fight again in 10 blocks (height "+strconv.FormatInt(loseH+15, 10)+")") {
		t.Errorf("expected 10-block guardian readiness: %q", status)
	}
	// At exactly loseH+15 the cooldown has passed: ready now.
	testing.SetHeight(loseH + 15)
	status = Render("player/" + addr.String())
	if !strings.Contains(status, "Ready to fight again now") {
		t.Errorf("expected ready-now after the cooldown: %q", status)
	}
}

// TestCompletedCountAndTotalQuests (UP-13): the count-only getters must
// agree with the copied CompletedList, before and after a completion.
// (UP-22: completing craftsmans-proof here also exercises the shared
// grantRewards path — the XP/rep assertions pin the consolidated
// reward grants.)
func TestCompletedCountAndTotalQuests(cur realm, t *testing.T) {
	smith := address("g1up13smith000000000000000000000000000000")
	testing.SetOriginCaller(smith)
	players.CreateCharacter(cross(cur), "UpThirteen")
	if CompletedCount(smith) != 0 {
		t.Errorf("expected 0 completed quests for a fresh character, got %d", CompletedCount(smith))
	}
	if TotalQuests() != len(ListQuests()) {
		t.Errorf("TotalQuests %d disagrees with ListQuests len %d", TotalQuests(), len(ListQuests()))
	}
	if TotalQuests() != 4 {
		t.Errorf("expected 4 quests in the catalog, got %d", TotalQuests())
	}
	guardianGrant(cur, smith, "iron_ore", 2)
	testing.SetOriginCaller(smith)
	crafting.Craft(cross(cur), "ember-blade")
	testing.SetOriginCaller(smith)
	msg := CompleteQuest(cross(cur), "craftsmans-proof")
	if !IsCompleted(smith, "craftsmans-proof") {
		t.Errorf("expected craftsmans-proof completed, msg %q", msg)
	}
	if CompletedCount(smith) != 1 {
		t.Errorf("expected 1 completed quest, got %d", CompletedCount(smith))
	}
	if len(CompletedList(smith)) != CompletedCount(smith) {
		t.Errorf("CompletedCount %d disagrees with CompletedList len %d", CompletedCount(smith), len(CompletedList(smith)))
	}
	p := players.GetPlayer(smith)
	if p.XP != 200 || p.Reputation != 15 {
		t.Errorf("expected XP 200 rep 15 after craftsmans-proof (grantRewards), got %+v", p)
	}
}
