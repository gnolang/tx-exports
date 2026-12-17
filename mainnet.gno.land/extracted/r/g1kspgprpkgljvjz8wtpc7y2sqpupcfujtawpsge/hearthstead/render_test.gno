package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func mustHave(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, p := range parts {
		if !strings.Contains(page, p) {
			t.Fatalf("page is missing %q", p)
		}
	}
}

func mustNotHave(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, p := range parts {
		if strings.Contains(page, p) {
			t.Fatalf("page should not contain %q", p)
		}
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	home := Render("")
	mustHave(t, home, "# 🏡 Hearthstead", "data:image/svg+xml;base64,", "All quiet", "No villagers yet", `<gno-form exec="Join">`, `<gno-form path="map">`, "Construction sites (0)")
	mustNotHave(t, home, "The tavern")
	mustHave(t, home, "Play in 3D", SiteURL+"client/?chain=onyx", "Onyx Faucet")

	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 100})
	id := Propose(cross(cur), "House", hx+1, hy)
	Contribute(cross(cur), id, "wood", 7)
	buildNow(Tavern, hx-2, hy)
	home = Render("")
	mustHave(t, home, "Alice", "Construction sites (1)", "**#1 House**", "7/40", "give 10", "The tavern", "Today's order")

	// The map by path and by query land on the same view.
	byPath := Render("map/" + itoa(hx) + "/" + itoa(hy))
	byQuery := Render("map?x=" + itoa(hx) + "&y=" + itoa(hy))
	if byPath != byQuery {
		t.Fatal("map by path and by query differ")
	}
	mustHave(t, byPath, "around "+coordName(hx, hy), "**Buildings here:** [Tavern", "**Villagers here:** [Alice]", "**#1 House**")
	far := Render("map/5/5")
	mustNotHave(t, far, "Villagers here", "#1 House")

	mustHave(t, Render("world"), "The world of Hearthstead", "data:image/svg+xml;base64,")
	v := Render("v/alice")
	mustHave(t, v, "# 🧑‍🌾 Alice", "**Peasant**", "Idle", "act on **your own** villager", `<gno-form exec="Travel">`, `<gno-form exec="StartJob">`, `<gno-form exec="Dress">`, `<gno-select name="gloves" value="golden gloves"`, "golden crown")
	StartJob(cross(cur), "farming")
	mustHave(t, Render("v/Alice"), "**Farming**", "done in")
	skip(4 * time.Hour)
	mustHave(t, Render("v/alice"), "Finished farming", "Collect")

	mustHave(t, Render("b/1"), "Tavern at", "The founders of Hearthstead", "data:image/svg+xml;base64,")
	cat := Render("build")
	mustHave(t, cat, "| House |", "Windmill 🔒", `<gno-select name="building" value="House"`, `<gno-form exec="Propose">`)
	mustNotHave(t, cat, `<gno-select name="building" value="Windmill"`, "<option")

	// New Phase 3 pages: Wardrobe & Town Hall & Market panel.
	wardrobe := Render("wardrobe")
	mustHave(t, wardrobe, "# 👗 Hearthstead Wardrobe", "data:image/svg+xml;base64,", "Wizard hat", `<gno-form exec="Dress">`, `<gno-select name="hat" value="wizard hat"`)
	buildNow(Market, hx+2, hy)
	homeWithMarket := Render("")
	mustHave(t, homeWithMarket, "Market Exchange", `<gno-form exec="Swap">`, `<gno-form exec="ContributeBundle">`, `<gno-columns>`)
	townPage := Render("town")
	mustHave(t, townPage, "# 🏛️ Hearthstead Town Hall", "Town Treasury", "Market Pool", "Buildings Directory", "Tavern")
}

func TestRenderHostilePaths(t *testing.T) {
	reset()
	for _, p := range []string{"v/", "v/<script>", "v/nobody", "b/0", "b/999", "b/-1", "b/abc", "map/-50/99999", "map/x/y", "map?x=<b>&y=1", "map?x=99999999999", "///", "v/a/b", "build/x", "world/2"} {
		out := Render(p)
		if out == "" {
			t.Fatalf("%q rendered nothing", p)
		}
		mustNotHave(t, out, "<script>", "<b>")
	}
	mustHave(t, Render("v/nobody"), "Nobody by that name")
	mustHave(t, Render("b/999"), "No such building")
	// Out-of-range coordinates are clamped to the edge of the world.
	mustHave(t, Render("map/-50/99999"), "around "+coordName(ViewW/2, WorldH-ViewH/2))
}

func TestTopVillagers(t *testing.T) {
	reset()
	for i, rep := range []int64{5, 50, 5, 70, 0} {
		a := chainAddr(i)
		villagers[a] = &Villager{Addr: a, Name: "v" + itoa(i), Rep: rep, Job: noJob}
		joinOrder = append(joinOrder, a)
	}
	top := topVillagers(3)
	if len(top) != 3 || top[0].Name != "v3" || top[1].Name != "v1" || top[2].Name != "v0" {
		t.Fatal("leaders should be v3, v1, v0 (earlier arrival wins a tie)")
	}
	if len(topVillagers(10)) != 5 {
		t.Fatal("should list everyone when fewer than 10")
	}
}
