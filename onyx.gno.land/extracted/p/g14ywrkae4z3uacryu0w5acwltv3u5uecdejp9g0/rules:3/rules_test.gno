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
