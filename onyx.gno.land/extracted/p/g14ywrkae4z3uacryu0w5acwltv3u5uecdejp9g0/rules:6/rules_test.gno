package rules

import (
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

func TestValidateName(t *testing.T) {
	good := []string{"Alice", "Li Bai", "X-9", "a_b", "Zy El-2"}
	for _, n := range good {
		if !ValidateName(n) {
			t.Errorf("expected %q to be valid", n)
		}
	}
	bad := []string{"", "a", "ThisNameIsFarTooLongForTheRealm", "bad!name", " lead", "trail ", "two  spaces", "tab\there", "semi;colon"}
	for _, n := range bad {
		if ValidateName(n) {
			t.Errorf("expected %q to be invalid", n)
		}
	}
}

func TestStageReq(t *testing.T) {
	xp, spirit, mat, amt, chance := StageReq(0)
	if xp != 50 || spirit != 20 || mat != "" || amt != 0 || chance != 100 {
		t.Errorf("stage 0 req wrong: %d %d %q %d %d", xp, spirit, mat, amt, chance)
	}
	_, _, mat, amt, chance = StageReq(2)
	if mat != "spirit_stone" || amt != 1 || chance != 90 {
		t.Errorf("stage 2 req wrong: %q %d %d", mat, amt, chance)
	}
	_, _, _, _, chance = StageReq(6)
	if chance != 50 {
		t.Errorf("stage 6 chance wrong: %d", chance)
	}
	_, _, _, _, chance = StageReq(7)
	if chance != 0 {
		t.Errorf("stage 7 (Ascendant) should have no further breakthrough, chance %d", chance)
	}
}

func TestBreakthroughRollDeterministic(t *testing.T) {
	a := address("g1alice00000000000000000000000000000000000")
	r1 := BreakthroughRoll(1000, a, 0)
	r2 := BreakthroughRoll(1000, a, 0)
	if r1 != r2 {
		t.Errorf("roll not deterministic: %d vs %d", r1, r2)
	}
	if r1 < 0 || r1 > 99 {
		t.Errorf("roll out of range: %d", r1)
	}
	r3 := BreakthroughRoll(1001, a, 0)
	if r3 == r1 {
		t.Errorf("expected different roll at different height (probabilistic check)")
	}
}

func TestTables(t *testing.T) {
	if len(Locations()) != 6 {
		t.Errorf("expected 6 locations, got %d", len(Locations()))
	}
	if len(Recipes()) != 3 {
		t.Errorf("expected 3 recipes, got %d", len(Recipes()))
	}
	if len(Techniques()) != 6 {
		t.Errorf("expected 6 techniques, got %d", len(Techniques()))
	}
	if len(Quests()) != 4 {
		t.Errorf("expected 4 quests, got %d", len(Quests()))
	}
	if _, ok := GetRecipe("ember-blade"); !ok {
		t.Errorf("ember-blade recipe missing")
	}
	if _, ok := GetTechnique("azure-dragon"); !ok {
		t.Errorf("azure-dragon technique missing")
	}
	if _, ok := GetQuest("sect-oath"); !ok {
		t.Errorf("sect-oath quest missing")
	}
	if _, ok := GetLocation("azure-river"); !ok {
		t.Errorf("azure-river location missing")
	}
}

func TestStageCapsCoverBreakthroughCosts(t *testing.T) {
	// Regression test for the 30 Nov integration finding: a fixed MaxSpirit
	// of 50 made stage-3+ breakthroughs impossible (stage 2->3 costs 80
	// spirit). Every stage's spirit cap must cover the cost of breaking
	// through FROM that stage, and caps must grow monotonically.
	prevSpirit := int64(0)
	prevHP := int64(0)
	for s := 0; s <= 7; s++ {
		ms := MaxSpiritForStage(types.Stage(s))
		mh := MaxHPForStage(types.Stage(s))
		if ms < prevSpirit || mh < prevHP {
			t.Errorf("stage %d caps decreased: spirit %d (prev %d), hp %d (prev %d)", s, ms, prevSpirit, mh, prevHP)
		}
		prevSpirit, prevHP = ms, mh
		if s < 7 {
			_, spiritCost, _, _, _ := StageReq(types.Stage(s))
			if ms < spiritCost {
				t.Errorf("stage %d MaxSpirit %d cannot pay breakthrough cost %d", s, ms, spiritCost)
			}
		}
	}
	if MaxSpiritForStage(types.Stage(0)) != 50 || MaxHPForStage(types.Stage(0)) != 100 {
		t.Errorf("stage 0 caps changed: spirit %d hp %d", MaxSpiritForStage(types.Stage(0)), MaxHPForStage(types.Stage(0)))
	}
}

// TestSanitizeRender: backticks become apostrophes, newlines become
// spaces, long input truncates at 80 runes, clean input passes through,
// and no breaking rune survives. (Audit F-09, Phase 2.)
// SOL-03/SOL-04: emphasis markers and link brackets are neutralized
// too, so a display name `__Alice__` renders literally (not bold)
// and a `[text](url)` payload cannot form a link outside a code span.
func TestSanitizeRender(t *testing.T) {
	if got := SanitizeRender("a`b\nc\rd"); got != "a'b c d" {
		t.Errorf("expected sanitized string, got %q", got)
	}
	if got := SanitizeRender("__Alice__"); got != "''Alice''" {
		t.Errorf("expected underscores neutralized, got %q", got)
	}
	if got := SanitizeRender("a*b [Claim](https://example.com)"); got != "a'b 'Claim'(https://example.com)" {
		t.Errorf("expected emphasis/link chars neutralized, got %q", got)
	}
	if got := SanitizeRender("clean/path-1"); got != "clean/path-1" {
		t.Errorf("expected clean input unchanged, got %q", got)
	}
	long := ""
	for i := 0; i < 100; i++ {
		long += "x"
	}
	if got := SanitizeRender(long); len(got) != 80 {
		t.Errorf("expected truncation to 80 runes, got len %d", len(got))
	}
	safe := SanitizeRender("`a`\n`b`\r`c`")
	for _, r := range safe {
		if r == '`' || r == '\n' || r == '\r' {
			t.Errorf("sanitization left a breaking rune in %q", safe)
		}
	}
	safe = SanitizeRender("__x__ *y* [t](u)")
	for _, r := range safe {
		if r == '`' || r == '\n' || r == '\r' || r == '*' || r == '_' || r == '[' || r == ']' {
			t.Errorf("sanitization left a markdown rune in %q", safe)
		}
	}
}

// UP-14: the ID-dispatch getters must return exactly the records the
// list APIs return, in the same order, and reject unknown IDs.
func TestCatalogDispatchEquivalence(t *testing.T) {
	for _, l := range Locations() {
		got, ok := GetLocation(l.ID)
		if !ok || got != l {
			t.Errorf("GetLocation(%q) = %+v, %v; want %+v", l.ID, got, ok, l)
		}
	}
	if _, ok := GetLocation("no-such-place"); ok {
		t.Errorf("GetLocation(unknown) should report not found")
	}
	for _, r := range Recipes() {
		got, ok := GetRecipe(r.ID)
		if !ok || got != r {
			t.Errorf("GetRecipe(%q) = %+v, %v; want %+v", r.ID, got, ok, r)
		}
	}
	if _, ok := GetRecipe("no-such-recipe"); ok {
		t.Errorf("GetRecipe(unknown) should report not found")
	}
	for _, tc := range Techniques() {
		got, ok := GetTechnique(tc.ID)
		if !ok || got != tc {
			t.Errorf("GetTechnique(%q) = %+v, %v; want %+v", tc.ID, got, ok, tc)
		}
	}
	if _, ok := GetTechnique("no-such-technique"); ok {
		t.Errorf("GetTechnique(unknown) should report not found")
	}
	for _, q := range Quests() {
		got, ok := GetQuest(q.ID)
		if !ok || got != q {
			t.Errorf("GetQuest(%q) = %+v, %v; want %+v", q.ID, got, ok, q)
		}
	}
	if _, ok := GetQuest("no-such-quest"); ok {
		t.Errorf("GetQuest(unknown) should report not found")
	}
}

// UP-22: the guardian requirement text is derived from the tuning
// constants — pin it byte-for-byte so a constant change that forgets
// the text (or vice versa) is caught here, not on the quest page.
func TestGuardianRequirementText(t *testing.T) {
	want := "Defeat the Ashen Guardian with FightGuardian (Qi Gathering+, 30 spirit + 1 Spirit Herb per attempt, 15-block cooldown; power = stage*20 + equipped power + equipped defense/2 + technique levels*10 + equipped spirit bonus/5; win chance 10-90% vs guardian power 120)."
	if got := guardianRequirement(); got != want {
		t.Errorf("guardianRequirement() = %q, want %q", got, want)
	}
}

// UP-22: the shared pagination helpers preserve the old per-realm
// semantics (clamp, past-end window). The panic paths (offset < 0,
// limit <= 0) are covered by the realm pagination tests, which call
// through crossing wrappers so revive can catch them.
func TestValidatePageAndPageWindow(t *testing.T) {
	if got := ValidatePage(0, 10, "test"); got != 10 {
		t.Errorf("ValidatePage(0, 10) = %d, want 10", got)
	}
	if got := ValidatePage(0, 500, "test"); got != MaxPageSize {
		t.Errorf("ValidatePage(0, 500) = %d, want %d (clamped)", got, MaxPageSize)
	}
	start, end := PageWindow(100, 10, 10)
	if start != 10 || end != 20 {
		t.Errorf("PageWindow(100, 10, 10) = (%d, %d), want (10, 20)", start, end)
	}
	start, end = PageWindow(100, 95, 10)
	if start != 95 || end != 100 {
		t.Errorf("PageWindow(100, 95, 10) = (%d, %d), want (95, 100)", start, end)
	}
	start, end = PageWindow(100, 100, 10)
	if start != 100 || end != 100 {
		t.Errorf("PageWindow(100, 100, 10) = (%d, %d), want (100, 100)", start, end)
	}
	start, end = PageWindow(0, 0, 10)
	if start != 0 || end != 0 {
		t.Errorf("PageWindow(0, 0, 10) = (%d, %d), want (0, 0)", start, end)
	}
}

// TestMaterialLookup (UP-16): the single registry returns the display
// name for every known material, and IsMaterial/MaterialName delegate
// to it — including MaterialName's fallback of returning an unknown ID
// unchanged.
func TestMaterialLookup(t *testing.T) {
	want := map[string]string{
		"spirit_herb":  "Spirit Herb",
		"iron_ore":     "Iron Ore",
		"spirit_stone": "Spirit Stone",
		"beast_core":   "Beast Core",
		"moon_petal":   "Moon Petal",
		"ancient_shard": "Ancient Shard",
	}
	for id, name := range want {
		got, ok := MaterialLookup(id)
		if !ok || got != name {
			t.Errorf("MaterialLookup(%q) = (%q, %v), want (%q, true)", id, got, ok, name)
		}
		if !IsMaterial(id) {
			t.Errorf("IsMaterial(%q) = false, want true", id)
		}
		if MaterialName(id) != name {
			t.Errorf("MaterialName(%q) = %q, want %q", id, MaterialName(id), name)
		}
	}
	if name, ok := MaterialLookup("no-such-material"); ok || name != "" {
		t.Errorf("MaterialLookup(unknown) = (%q, %v), want (\"\", false)", name, ok)
	}
	if IsMaterial("no-such-material") {
		t.Errorf("IsMaterial(unknown) = true, want false")
	}
	if MaterialName("no-such-material") != "no-such-material" {
		t.Errorf("MaterialName(unknown) = %q, want the ID unchanged", MaterialName("no-such-material"))
	}
}
