package crafting

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

// createChar registers a character for addr. The caller must have run
// testing.SetOriginCaller(addr) in the test body first.
func createChar(cur realm, addr address, name string) {
	players.CreateCharacter(cross(cur), name)
}

// grantMaterial grants amt of matID to addr as if the call came from the
// world realm (Harvest). The caller must have run
// testing.SetRealm(testing.NewCodeRealm(types.RealmWorld)) in the test
// body first, and must restore a user caller with testing.SetOriginCaller
// before any user call afterwards. This simulates ONLY the provisioning
// step; the Craft under test still runs the real cross-realm
// ConsumeMaterials + MintArtifact path.
func grantMaterial(cur realm, to address, matID string, amt int64) {
	players.AddMaterial(cross(cur), to, matID, amt)
}

func TestCraftHistoryFormat(cur realm, t *testing.T) {
	ember, ok := GetRecipe("ember-blade")
	if !ok {
		t.Fatalf("expected ember-blade recipe to exist")
	}
	got := BuildCraftHistory("Alice", ember)
	want := "Forged by Alice from 3x iron_ore at Ashen Ruins"
	if got != want {
		t.Errorf("expected history %q, got %q", want, got)
	}
	ring, ok := GetRecipe("spirit-ring")
	if !ok {
		t.Fatalf("expected spirit-ring recipe to exist")
	}
	got = BuildCraftHistory("Alice", ring)
	want = "Forged by Alice from 2x spirit_herb + 1x spirit_stone at Azure River Valley"
	if got != want {
		t.Errorf("expected history %q, got %q", want, got)
	}
	plate, ok := GetRecipe("mountain-plate")
	if !ok {
		t.Fatalf("expected mountain-plate recipe to exist")
	}
	got = BuildCraftHistory("Bob", plate)
	want = "Forged by Bob from 2x iron_ore + 1x beast_core at Spirit Beast Forest"
	if got != want {
		t.Errorf("expected history %q, got %q", want, got)
	}
	if _, ok := GetRecipe("no-such-recipe"); ok {
		t.Errorf("expected unknown recipe lookup to report missing")
	}
	if len(ListRecipes()) != 3 {
		t.Errorf("expected 3 recipes, got %d", len(ListRecipes()))
	}
}

func TestCraftWithoutCharacterAborts(cur realm, t *testing.T) {
	ghost := address("g1ghost0000000000000000000000000000000000")
	testing.SetOriginCaller(ghost)
	aborted := revive(func() {
		Craft(cross(cur), "ember-blade")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character rejection, got %#v", aborted)
	}
}

func TestCraftUnknownRecipeAborts(cur realm, t *testing.T) {
	alice := address("g1alice00000000000000000000000000000000000")
	testing.SetOriginCaller(alice)
	createChar(cur, alice, "Alice")
	aborted := revive(func() {
		Craft(cross(cur), "no-such-recipe")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unknown recipe") {
		t.Errorf("expected unknown-recipe rejection, got %#v", aborted)
	}
	if CraftCount(alice) != 0 {
		t.Errorf("expected craft count 0 after rejected craft, got %d", CraftCount(alice))
	}
}

func TestCraftMissingMaterialsAbortsAndConsumesNothing(cur realm, t *testing.T) {
	bob := address("g1bob0000000000000000000000000000000000000")
	testing.SetOriginCaller(bob)
	createChar(cur, bob, "Bob")
	// Starter materials: 2x spirit_herb, 1x iron_ore, nothing else.
	beforeTotal := TotalCrafted()
	cases := []struct {
		recipe string
		want   string
	}{
		// UP-12: the preflight "missing X xN" message is gone — the
		// failure now comes from ConsumeMaterials and names the
		// material, the required amount, and the amount held.
		{"ember-blade", "insufficient material: iron_ore (need 3, have 1)"},
		{"spirit-ring", "insufficient material: spirit_stone (need 1, have 0)"},
		{"mountain-plate", "insufficient material: iron_ore (need 2, have 1)"},
	}
	for _, c := range cases {
		aborted := revive(func() {
			Craft(cross(cur), c.recipe)
		})
		msg, ok := aborted.(string)
		if !ok || !strings.Contains(msg, c.want) {
			t.Errorf("craft %q: expected %q rejection, got %#v", c.recipe, c.want, aborted)
		}
	}
	// Nothing was consumed by any failed attempt.
	if players.GetMaterial(bob, "spirit_herb") != 2 || players.GetMaterial(bob, "iron_ore") != 1 {
		t.Errorf("expected starter materials untouched (herb 2, ore 1), got herb %d, ore %d",
			players.GetMaterial(bob, "spirit_herb"), players.GetMaterial(bob, "iron_ore"))
	}
	if players.GetMaterial(bob, "spirit_stone") != 0 || players.GetMaterial(bob, "beast_core") != 0 {
		t.Errorf("expected no spirit_stone/beast_core, got %d / %d",
			players.GetMaterial(bob, "spirit_stone"), players.GetMaterial(bob, "beast_core"))
	}
	if CraftCount(bob) != 0 {
		t.Errorf("expected craft count 0 after failed crafts, got %d", CraftCount(bob))
	}
	if TotalCrafted() != beforeTotal {
		t.Errorf("expected total crafted unchanged (%d), got %d", beforeTotal, TotalCrafted())
	}
}

func TestCraftSuccessEmberBlade(cur realm, t *testing.T) {
	carol := address("g1carol00000000000000000000000000000000000")
	testing.SetOriginCaller(carol)
	createChar(cur, carol, "Carol")
	// Top the starter 1x iron_ore up to the 3x the recipe needs.
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, carol, "iron_ore", 2)
	testing.SetOriginCaller(carol)

	beforeTotal := TotalCrafted()
	id := Craft(cross(cur), "ember-blade")
	if CraftCount(carol) != 1 {
		t.Errorf("expected craft count 1, got %d", CraftCount(carol))
	}
	if TotalCrafted() != beforeTotal+1 {
		t.Errorf("expected total crafted to grow by 1, got %d (was %d)", TotalCrafted(), beforeTotal)
	}
	// Exact consumption: 3x iron_ore gone, 2x spirit_herb untouched.
	if players.GetMaterial(carol, "iron_ore") != 0 {
		t.Errorf("expected iron_ore 0 after craft, got %d", players.GetMaterial(carol, "iron_ore"))
	}
	if players.GetMaterial(carol, "spirit_herb") != 2 {
		t.Errorf("expected spirit_herb still 2 after craft, got %d", players.GetMaterial(carol, "spirit_herb"))
	}
	// The minted artifact carries full, correct provenance.
	a, ok := artifacts.GetArtifact(id)
	if !ok {
		t.Fatalf("expected artifact #%d to exist", id)
	}
	if a.Owner != carol || a.Name != "Ember Blade" || a.Category != "Weapon" || a.Rarity != 1 {
		t.Errorf("unexpected artifact identity: %+v", a)
	}
	if a.Power != 25 || a.Defense != 0 || a.SpiritBonus != 0 {
		t.Errorf("unexpected artifact stats: %+v", a)
	}
	if a.CraftedBy != carol {
		t.Errorf("expected CraftedBy == carol, got %q", a.CraftedBy.String())
	}
	if a.OriginRealm != types.RealmCrafting {
		t.Errorf("expected OriginRealm == crafting realm %q, got %q", types.RealmCrafting, a.OriginRealm)
	}
	if a.MaterialOrigin != "Ashen Ruins" {
		t.Errorf("expected MaterialOrigin %q, got %q", "Ashen Ruins", a.MaterialOrigin)
	}
	wantHistory := "Forged by Carol from 3x iron_ore at Ashen Ruins"
	if a.CraftHistory != wantHistory {
		t.Errorf("expected history %q, got %q", wantHistory, a.CraftHistory)
	}
	if a.Equipped {
		t.Errorf("expected new artifact to start unequipped")
	}
	if !artifacts.PlayerHasCrafted(carol) {
		t.Errorf("expected PlayerHasCrafted(carol) to be true after crafting")
	}
}

func TestCraftSuccessSpiritRing(cur realm, t *testing.T) {
	dave := address("g1dave000000000000000000000000000000000000")
	testing.SetOriginCaller(dave)
	createChar(cur, dave, "Dave")
	// Starter already holds 2x spirit_herb; grant the 1x spirit_stone.
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, dave, "spirit_stone", 1)
	testing.SetOriginCaller(dave)

	id := Craft(cross(cur), "spirit-ring")
	if players.GetMaterial(dave, "spirit_herb") != 0 || players.GetMaterial(dave, "spirit_stone") != 0 {
		t.Errorf("expected herbs and stones consumed to 0, got herb %d, stone %d",
			players.GetMaterial(dave, "spirit_herb"), players.GetMaterial(dave, "spirit_stone"))
	}
	if players.GetMaterial(dave, "iron_ore") != 1 {
		t.Errorf("expected untouched iron_ore still 1, got %d", players.GetMaterial(dave, "iron_ore"))
	}
	a, ok := artifacts.GetArtifact(id)
	if !ok {
		t.Fatalf("expected artifact #%d to exist", id)
	}
	if a.Name != "Ring of Flowing Qi" || a.Category != "Ring" || a.Rarity != 2 || a.SpiritBonus != 30 {
		t.Errorf("unexpected ring artifact: %+v", a)
	}
	if a.CraftedBy != dave || a.OriginRealm != types.RealmCrafting {
		t.Errorf("unexpected ring provenance: %+v", a)
	}
	if !strings.Contains(a.CraftHistory, "2x spirit_herb + 1x spirit_stone") || !strings.Contains(a.CraftHistory, "Azure River Valley") {
		t.Errorf("expected history to name mats and material origin, got %q", a.CraftHistory)
	}
	if !strings.Contains(a.CraftHistory, "Forged by Dave") {
		t.Errorf("expected history to name the crafter, got %q", a.CraftHistory)
	}
}

func TestDuplicateCraftOnlyWhileMaterialsLast(cur realm, t *testing.T) {
	erin := address("g1erin000000000000000000000000000000000000")
	testing.SetOriginCaller(erin)
	createChar(cur, erin, "Erin")
	// Starter 1x + granted 5x = 6x iron_ore: exactly two ember-blades.
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, erin, "iron_ore", 5)
	testing.SetOriginCaller(erin)

	beforeTotal := TotalCrafted()
	id1 := Craft(cross(cur), "ember-blade")
	id2 := Craft(cross(cur), "ember-blade")
	if id1 == id2 {
		t.Errorf("expected two distinct artifact IDs, got %d twice", id1)
	}
	if CraftCount(erin) != 2 || TotalCrafted() != beforeTotal+2 {
		t.Errorf("expected 2 crafts (count %d, total %d vs %d)", CraftCount(erin), TotalCrafted(), beforeTotal)
	}
	if players.GetMaterial(erin, "iron_ore") != 0 {
		t.Errorf("expected iron_ore depleted to 0 after two crafts, got %d", players.GetMaterial(erin, "iron_ore"))
	}
	// Third craft must abort: materials are gone.
	aborted := revive(func() {
		Craft(cross(cur), "ember-blade")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "insufficient material: iron_ore (need 3, have 0)") {
		t.Errorf("expected depleted-materials rejection, got %#v", aborted)
	}
	if CraftCount(erin) != 2 || TotalCrafted() != beforeTotal+2 {
		t.Errorf("expected counts unchanged after failed third craft (count %d, total %d)", CraftCount(erin), TotalCrafted())
	}
}

func TestCraftByNonUserAborts(cur realm, t *testing.T) {
	frank := address("g1frank00000000000000000000000000000000000")
	testing.SetOriginCaller(frank)
	createChar(cur, frank, "Frank")
	// A realm (not a user) calling Craft must abort.
	testing.SetRealm(testing.NewCodeRealm(types.RealmCrafting))
	aborted := revive(func() {
		Craft(cross(cur), "ember-blade")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "direct user call required") {
		t.Errorf("expected non-user Craft rejection, got %#v", aborted)
	}
}

func TestCraftReadsAndRender(cur realm, t *testing.T) {
	grace := address("g1grace00000000000000000000000000000000000")
	testing.SetOriginCaller(grace)
	createChar(cur, grace, "Grace")
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, grace, "iron_ore", 2)
	testing.SetOriginCaller(grace)
	id := Craft(cross(cur), "ember-blade")

	home := Render("")
	for _, want := range []string{"Crafting", "Ember Blade", "Ring of Flowing Qi", "Mountain Heart Plate", "3x iron_ore", "2x spirit_herb + 1x spirit_stone"} {
		if !strings.Contains(home, want) {
			t.Errorf("home render missing %q: %q", want, home)
		}
	}
	if !strings.Contains(home, strconv.FormatInt(TotalCrafted(), 10)) {
		t.Errorf("home render missing total crafted count: %q", home)
	}
	playerPage := Render("player/" + grace.String())
	if !strings.Contains(playerPage, "Artifacts crafted: 1") {
		t.Errorf("player render missing craft count: %q", playerPage)
	}
	if !strings.Contains(playerPage, "Ember Blade") || !strings.Contains(playerPage, "(crafted by you)") {
		t.Errorf("player render missing crafted artifact: %q", playerPage)
	}
	a, _ := artifacts.GetArtifact(id)
	if !strings.Contains(playerPage, "#"+strconv.FormatInt(a.ID, 10)) {
		t.Errorf("player render missing artifact ID: %q", playerPage)
	}
	bad := Render("nonsense/path")
	if !strings.Contains(bad, "Unknown path") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
	emptyPlayer := Render("player/g1ghost0000000000000000000000000000000000")
	if !strings.Contains(emptyPlayer, "Artifacts crafted: 0") {
		t.Errorf("expected empty player page to show 0 crafts, got %q", emptyPlayer)
	}
}

// TestBuildCraftHistorySanitizesPlayerName (SOL-04): a display name
// with markdown emphasis must be sanitized where it enters the stored
// history — while the recipe's material IDs (iron_ore) stay intact,
// because the whole stored string is echoed verbatim into Render.
func TestBuildCraftHistorySanitizesPlayerName(cur realm, t *testing.T) {
	ember, ok := GetRecipe("ember-blade")
	if !ok {
		t.Fatalf("expected ember-blade recipe to exist")
	}
	got := BuildCraftHistory("__Alice__", ember)
	want := "Forged by ''Alice'' from 3x iron_ore at Ashen Ruins"
	if got != want {
		t.Errorf("expected history %q, got %q", want, got)
	}
	if strings.Contains(got, "__Alice__") {
		t.Errorf("history left the raw player name in place: %q", got)
	}
}

// TestRenderPlayerPaged (UP-10): the crafting profile must page the owned
// artifact list (50 per page) while keeping the global counts exact.
func TestRenderPlayerPaged(cur realm, t *testing.T) {
	prof := address("g1prof00000000000000000000000000000000000")
	testing.SetOriginCaller(prof)
	createChar(cur, prof, "Prof")
	// 51 ember-blades: starter 1x iron_ore + 152 granted = 153 = 51x3.
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, prof, "iron_ore", 152)
	testing.SetOriginCaller(prof)
	for i := 0; i < 51; i++ {
		Craft(cross(cur), "ember-blade")
	}
	page1 := Render("player/" + prof.String())
	if !strings.Contains(page1, "- Artifacts crafted: 51") || !strings.Contains(page1, "- Artifacts owned: 51") || !strings.Contains(page1, "- Crafted artifacts still owned: 51") {
		t.Errorf("profile page 1 missing exact global counts: %q", page1)
	}
	if !strings.Contains(page1, "Showing 50 of 51 artifacts") {
		t.Errorf("profile page 1 missing showing line: %q", page1)
	}
	if !strings.Contains(page1, "Next page: `player/"+prof.String()+"/50`") {
		t.Errorf("profile page 1 missing next-page link: %q", page1)
	}
	page2 := Render("player/" + prof.String() + "/50")
	if !strings.Contains(page2, "Showing 1 of 51 artifacts") {
		t.Errorf("profile page 2 missing showing line: %q", page2)
	}
	// The global counts stay exact on page 2 — they are not page-scoped.
	if !strings.Contains(page2, "- Crafted artifacts still owned: 51") {
		t.Errorf("profile page 2 must keep the exact global crafted count: %q", page2)
	}
	if !strings.Contains(page2, "Previous page: `player/"+prof.String()+"/0`") {
		t.Errorf("profile page 2 missing previous-page link: %q", page2)
	}
	far := Render("player/" + prof.String() + "/500")
	if !strings.Contains(far, "Showing 0 of 51") || !strings.Contains(far, "past the end of") {
		t.Errorf("out-of-range profile page must be an empty page with an out-of-range note: %q", far)
	}
}

// TestRenderRecipeStats (UP-20): the recipe list shows each result's
// stats with the artifact pages' labels.
func TestRenderRecipeStats(cur realm, t *testing.T) {
	home := Render("")
	for _, want := range []string{
		"Ember Blade** — Rare Weapon (Power 25, Defense 0, Spirit Bonus 0)",
		"Ring of Flowing Qi** — Epic Ring (Power 0, Defense 0, Spirit Bonus 30)",
		"Mountain Heart Plate** — Epic Armor (Power 0, Defense 30, Spirit Bonus 0)",
	} {
		if !strings.Contains(home, want) {
			t.Errorf("home render missing recipe stats %q", want)
		}
	}
}

// TestRenderProfileChecklist (UP-21): the crafting profile lists every
// recipe's required vs owned vs shortage, with the harvest location for
// each shortage; a recipe whose materials are all held reads ready.
func TestRenderProfileChecklist(cur realm, t *testing.T) {
	check := address("g1check00000000000000000000000000000000000")
	testing.SetOriginCaller(check)
	createChar(cur, check, "Check")
	// Starter materials: 2x spirit_herb, 1x iron_ore, nothing else.
	page := Render("player/" + check.String())
	for _, want := range []string{
		"Recipe checklist",
		"Ember Blade (`ember-blade`) — missing materials",
		"Iron Ore: need 3, have 1 — short 2 — harvest at Ashen Ruins",
		"Ring of Flowing Qi (`spirit-ring`) — missing materials",
		"Spirit Herb: need 2, have 2",
		"Spirit Stone: need 1, have 0 — short 1 — harvest at Forgotten Mountain",
		"Mountain Heart Plate (`mountain-plate`) — missing materials",
		"Beast Core: need 1, have 0 — short 1 — harvest at Spirit Beast Forest",
	} {
		if !strings.Contains(page, want) {
			t.Errorf("profile checklist missing %q", want)
		}
	}
	// Grant the 2 missing iron ore: ember-blade becomes ready, and the
	// mountain-plate's ore line is satisfied (beast core still short).
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	grantMaterial(cur, check, "iron_ore", 2)
	page = Render("player/" + check.String())
	if !strings.Contains(page, "Ember Blade (`ember-blade`) — ready to craft") {
		t.Errorf("expected ember-blade ready after granting ore, got %q", page)
	}
	if !strings.Contains(page, "Iron Ore: need 3, have 3") {
		t.Errorf("expected ore line to show have 3, got %q", page)
	}
	if strings.Contains(page, "Ember Blade (`ember-blade`) — missing materials") {
		t.Errorf("ember-blade must not read missing after granting ore")
	}
	// The checklist is first-page only: page 2 has no checklist.
	page2 := Render("player/" + check.String() + "/50")
	if strings.Contains(page2, "Recipe checklist") {
		t.Errorf("checklist must not repeat on page 2")
	}
}
