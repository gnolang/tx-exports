package world

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/crafting"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/sects"
)

// Test addresses are literal bech32 values, one fresh address per test.
// Realm state persists across test functions in one run, so every test
// uses a distinct address and asserts relative changes (before/after
// deltas), never absolute totals.

func TestHarvestSuccess(cur realm, t *testing.T) {
	wren := address("g1wren000000000000000000000000000000000000")
	testing.SetOriginCaller(wren)
	testing.SetHeight(1000)
	players.CreateCharacter(cross(cur), "Wren")
	before := players.GetMaterial(wren, "spirit_herb") // 2 starter herbs
	msg := Harvest(cross(cur), "azure-river")
	if !strings.Contains(msg, "Spirit Herb") {
		t.Errorf("expected harvest message to name Spirit Herb, got %q", msg)
	}
	if !strings.Contains(msg, "Azure River") {
		t.Errorf("expected harvest message to name the location, got %q", msg)
	}
	if got := players.GetMaterial(wren, "spirit_herb"); got != before+2 {
		t.Errorf("expected %d spirit herbs after harvest, got %d", before+2, got)
	}
	if got := players.GetLastHarvest(wren, "azure-river"); got != 1000 {
		t.Errorf("expected last harvest height 1000, got %d", got)
	}
}

func TestHarvestCooldown(cur realm, t *testing.T) {
	ash := address("g1ash0000000000000000000000000000000000000")
	testing.SetOriginCaller(ash)
	testing.SetHeight(3000)
	players.CreateCharacter(cross(cur), "Ash")
	Harvest(cross(cur), "azure-river")
	before := players.GetMaterial(ash, "spirit_herb")
	// Immediate re-harvest at the same height must abort: the land needs
	// 10 blocks to recover.
	aborted := revive(func() {
		Harvest(cross(cur), "azure-river")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "needs time to recover") {
		t.Errorf("expected cooldown abort, got %#v", aborted)
	}
	if got := players.GetMaterial(ash, "spirit_herb"); got != before {
		t.Errorf("expected herbs unchanged at %d after rejected harvest, got %d", before, got)
	}
	// 9 blocks later is still too soon; at exactly +10 it is allowed.
	testing.SetHeight(3009)
	aborted = revive(func() {
		Harvest(cross(cur), "azure-river")
	})
	if msg, ok := aborted.(string); !ok || !strings.Contains(msg, "needs time to recover") {
		t.Errorf("expected cooldown abort at +9 blocks, got %#v", aborted)
	}
	testing.SetHeight(3010)
	Harvest(cross(cur), "azure-river")
	if got := players.GetMaterial(ash, "spirit_herb"); got != before+2 {
		t.Errorf("expected %d spirit herbs after cooldown harvest, got %d", before+2, got)
	}
}

func TestHarvestStageGate(cur realm, t *testing.T) {
	bryn := address("g1bryn000000000000000000000000000000000000")
	testing.SetOriginCaller(bryn)
	players.CreateCharacter(cross(cur), "Bryn")
	// Mortal cannot harvest the Celestial Trial Grounds (Golden Core).
	aborted := revive(func() {
		Harvest(cross(cur), "celestial-trial")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "stage too low") {
		t.Errorf("expected stage-gate abort, got %#v", aborted)
	}
	if got := players.GetMaterial(bryn, "ancient_shard"); got != 0 {
		t.Errorf("expected no ancient shards after rejected harvest, got %d", got)
	}
}

func TestHarvestUnknownLocation(cur realm, t *testing.T) {
	cale := address("g1cale000000000000000000000000000000000000")
	testing.SetOriginCaller(cale)
	players.CreateCharacter(cross(cur), "Cale")
	aborted := revive(func() {
		Harvest(cross(cur), "nowhere-at-all")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "unknown location") {
		t.Errorf("expected unknown-location abort, got %#v", aborted)
	}
}

func TestHarvestNoCharacter(cur realm, t *testing.T) {
	dara := address("g1dara000000000000000000000000000000000000")
	testing.SetOriginCaller(dara)
	// Dara never created a character.
	aborted := revive(func() {
		Harvest(cross(cur), "azure-river")
	})
	msg, ok := aborted.(string)
	if !ok || !strings.Contains(msg, "no character") {
		t.Errorf("expected no-character abort, got %#v", aborted)
	}
}

func TestGetLocationAndListLocations(cur realm, t *testing.T) {
	loc, ok := GetLocation("azure-river")
	if !ok {
		t.Fatalf("expected azure-river to exist")
	}
	if loc.MaterialID != "spirit_herb" || loc.MaterialAmt != 2 {
		t.Errorf("unexpected azure-river yield: %+v", loc)
	}
	if loc.MinStage.Name() != "Mortal" {
		t.Errorf("expected azure-river MinStage Mortal, got %s", loc.MinStage.Name())
	}
	if _, ok := GetLocation("no-such-place"); ok {
		t.Errorf("expected unknown location lookup to report false")
	}
	locs := ListLocations()
	if len(locs) != 6 {
		t.Errorf("expected 6 locations, got %d", len(locs))
	}
	seen := map[string]bool{}
	for _, l := range locs {
		if seen[l.ID] {
			t.Errorf("duplicate location id %q", l.ID)
		}
		seen[l.ID] = true
	}
}

func TestRenderRoutes(cur realm, t *testing.T) {
	emma := address("g1emma000000000000000000000000000000000000")
	testing.SetOriginCaller(emma)
	testing.SetHeight(2000)
	players.CreateCharacter(cross(cur), "Emma")
	Harvest(cross(cur), "azure-river")

	home := Render("")
	if !strings.Contains(home, "RealmCraft") || !strings.Contains(home, "Azure River") {
		t.Errorf("home render missing title/locations: %q", home)
	}
	if !strings.Contains(home, "CreateCharacter") {
		t.Errorf("home render missing how-to-begin: %q", home)
	}

	help := Render("player")
	if !strings.Contains(help, "/player/<address>") {
		t.Errorf("player help render missing address hint: %q", help)
	}

	dash := Render("player/" + emma.String())
	if !strings.Contains(dash, "Emma") || !strings.Contains(dash, "Mortal") {
		t.Errorf("dashboard missing name/stage: %q", dash)
	}
	if !strings.Contains(dash, "Next breakthrough") {
		t.Errorf("dashboard missing breakthrough progress: %q", dash)
	}

	inv := Render("player/" + emma.String() + "/inventory")
	if !strings.Contains(inv, "Spirit Herb x4") {
		t.Errorf("inventory missing harvested herbs (2 starter + 2): %q", inv)
	}

	tech := Render("player/" + emma.String() + "/techniques")
	if !strings.Contains(tech, "Library") || !strings.Contains(tech, "Ninefold Body Tempering") {
		t.Errorf("techniques render missing library: %q", tech)
	}

	cult := Render("player/" + emma.String() + "/cultivation")
	if !strings.Contains(cult, "Cultivation") || !strings.Contains(cult, "Golden Core") {
		t.Errorf("cultivation render missing stage table: %q", cult)
	}

	locs := Render("world/locations")
	if !strings.Contains(locs, "Forgotten Mountain") || !strings.Contains(locs, "Celestial Trial") {
		t.Errorf("locations render missing locations: %q", locs)
	}
	if !strings.Contains(Render("world"), "Forgotten Mountain") {
		t.Errorf("world render should alias the locations page")
	}

	qs := Render("world/quests")
	if !strings.Contains(qs, "First Steps") || !strings.Contains(qs, "Craftsman") {
		t.Errorf("quests render missing quests: %q", qs)
	}

	arts := Render("artifacts")
	if !strings.Contains(arts, "Artifacts forged") {
		t.Errorf("artifacts render missing totals: %q", arts)
	}

	sects := Render("sects")
	if !strings.Contains(sects, "Sects") {
		t.Errorf("sects render missing title: %q", sects)
	}

	lb := Render("leaderboard")
	if !strings.Contains(lb, "Emma") {
		t.Errorf("leaderboard missing Emma: %q", lb)
	}

	// Paged leaderboard (Phase 3): "leaderboard/<offset>" is the page of
	// 10 starting at that offset, with the same total line.
	lb0 := Render("leaderboard/0")
	if !strings.Contains(lb0, "Emma") || !strings.Contains(lb0, "Showing ") {
		t.Errorf("leaderboard/0 should match the first page: %q", lb0)
	}
	lbFar := Render("leaderboard/1000000")
	if !strings.Contains(lbFar, "Showing 0 of") || !strings.Contains(lbFar, "past the end of") || strings.Contains(lbFar, "No cultivators yet") {
		t.Errorf("leaderboard past the end should be an empty page with a total and an out-of-range note (not the empty-collection text): %q", lbFar)
	}
	lbBad := Render("leaderboard/not-a-number")
	if !strings.Contains(lbBad, "mists shift") {
		t.Errorf("leaderboard/<non-number> should be an unknown path: %q", lbBad)
	}
	lbNeg := Render("leaderboard/-10")
	if !strings.Contains(lbNeg, "mists shift") {
		t.Errorf("leaderboard/<negative> should be an unknown path: %q", lbNeg)
	}
}

func TestRenderUnknownPlayerAndPath(cur realm, t *testing.T) {
	iris := address("g1iris000000000000000000000000000000000000")
	unknown := Render("player/" + iris.String())
	if !strings.Contains(unknown, "Unknown cultivator") {
		t.Errorf("expected unknown-cultivator page, got %q", unknown)
	}
	bad := Render("a/path/that/does/not/exist")
	if !strings.Contains(bad, "mists shift") {
		t.Errorf("expected unknown-path page, got %q", bad)
	}
	sub := Render("player/" + iris.String() + "/inventory")
	if !strings.Contains(sub, "Unknown cultivator") {
		t.Errorf("expected unknown-cultivator page for sub-route, got %q", sub)
	}
}

// TestRenderDashboardLinksAndReadiness (UP-06 + UP-09): the dashboard's
// "More:" line must link the real subpage routes (with the shared
// /player/<addr>/ prefix), and it must show cultivate readiness.
func TestRenderDashboardLinksAndReadiness(cur realm, t *testing.T) {
	dash := address("g1dash000000000000000000000000000000000000")
	testing.SetOriginCaller(dash)
	testing.SetHeight(6000)
	players.CreateCharacter(cross(cur), "Dash")
	d := Render("player/" + dash.String())
	prefix := "/player/" + dash.String() + "/"
	for _, sub := range []string{"inventory", "techniques", "cultivation"} {
		if !strings.Contains(d, "`"+prefix+sub+"`") {
			t.Errorf("dashboard must link the real subpage %q: %q", prefix+sub, d)
		}
	}
	if strings.Contains(d, "`, `/techniques`") || strings.Contains(d, "`, `/cultivation`") {
		t.Errorf("dashboard must not print bare subpage routes: %q", d)
	}
	if !strings.Contains(d, "- Cultivate: ready now") {
		t.Errorf("dashboard must show cultivate readiness for a fresh character: %q", d)
	}
}

// TestRenderInventoryPaged (UP-10): the world inventory must page its
// artifact section (10 per page) with Previous/Next links.
func TestRenderInventoryPaged(cur realm, t *testing.T) {
	inv := address("g1inv0000000000000000000000000000000000000")
	testing.SetOriginCaller(inv)
	players.CreateCharacter(cross(cur), "Inv")
	// Top the starter 1x iron_ore up to 34x: 11 ember-blades at 3x each.
	testing.SetRealm(testing.NewCodeRealm(types.RealmWorld))
	players.AddMaterial(cross(cur), inv, "iron_ore", 33)
	testing.SetOriginCaller(inv)
	for i := 0; i < 11; i++ {
		crafting.Craft(cross(cur), "ember-blade")
	}
	page1 := Render("player/" + inv.String() + "/inventory")
	if !strings.Contains(page1, "Showing 10 of 11 artifacts") {
		t.Errorf("inventory page 1 missing showing line: %q", page1)
	}
	if !strings.Contains(page1, "Next page: `/player/"+inv.String()+"/inventory/10`") {
		t.Errorf("inventory page 1 missing next-page link: %q", page1)
	}
	page2 := Render("player/" + inv.String() + "/inventory/10")
	if !strings.Contains(page2, "Showing 1 of 11 artifacts") {
		t.Errorf("inventory page 2 missing showing line: %q", page2)
	}
	if !strings.Contains(page2, "Previous page: `/player/"+inv.String()+"/inventory/0`") {
		t.Errorf("inventory page 2 missing previous-page link: %q", page2)
	}
	far := Render("player/" + inv.String() + "/inventory/100")
	if !strings.Contains(far, "Showing 0 of 11") || !strings.Contains(far, "past the end of") {
		t.Errorf("out-of-range inventory page must be an empty page with an out-of-range note: %q", far)
	}
}

// TestRenderSectsPaged (UP-10): the world sect directory must page with
// Previous/Next links, and an out-of-range offset must say so.
func TestRenderSectsPaged(cur realm, t *testing.T) {
	ws := address("g1wsct000000000000000000000000000000000000")
	testing.SetOriginCaller(ws)
	players.CreateCharacter(cross(cur), "Wsct")
	testing.SetRealm(testing.NewCodeRealm(types.RealmCultivation))
	players.GrantXP(cross(cur), ws, 100)
	testing.SetOriginCaller(ws)
	sects.CreateSect(cross(cur), "World Sect", "From the world tests")
	page1 := Render("sects")
	if !strings.Contains(page1, "World Sect") || !strings.Contains(page1, "Showing ") {
		t.Errorf("sect directory missing the sect: %q", page1)
	}
	_, total := sects.ListSectsPaged(0, 50)
	far := Render("sects/" + strconv.FormatInt(total+100, 10))
	if !strings.Contains(far, "Showing 0 of") || !strings.Contains(far, "past the end of") {
		t.Errorf("out-of-range sect directory must be an empty page with an out-of-range note: %q", far)
	}
}
