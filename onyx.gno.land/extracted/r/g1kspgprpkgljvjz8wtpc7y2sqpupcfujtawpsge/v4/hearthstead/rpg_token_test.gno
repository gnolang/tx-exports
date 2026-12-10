package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestHearthTokenAndUpgrades(cur realm, t *testing.T) {
	reset()
	if TokenName() != "Hearthstead Coin" || TokenSymbol() != "HEARTH" || TokenDecimals() != 0 {
		t.Fatal("bad token metadata")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")

	// Supply equals villagers + treasury + market pool and is conserved on Transfer & upgrades.
	eq(t, "initial supply", TotalSupply(), 10+defaultMarketPool[Gold])
	eq(t, "alice balance", BalanceOf(alice), 5)

	testing.SetRealm(testing.NewUserRealm(alice))
	give(alice, Bundle{Gold: 300, Food: 50})
	supplyBefore := TotalSupply()
	Transfer(cross(cur), bob, 15)
	eq(t, "supply conserved on Transfer", TotalSupply(), supplyBefore)
	eq(t, "bob received HEARTH", BalanceOf(bob), 20)
	mustAbort(t, "yourself", func() { Transfer(cross(cur), alice, 1) })
	mustAbort(t, "not a Hearthstead villager", func() { Transfer(cross(cur), carol, 1) })

	// ExpandFarm twice: 8 -> 10 -> 12 plots; HEARTH flows to treasury (supply conserved).
	ExpandFarm(cross(cur))
	eq(t, "plots after 1st expand", int64(villagers[alice].maxPlots()), 10)
	ExpandFarm(cross(cur))
	eq(t, "plots after 2nd expand", int64(villagers[alice].maxPlots()), 12)
	mustAbort(t, "at maximum", func() { ExpandFarm(cross(cur)) })

	// UpgradeEnergy twice: 4 -> 5 -> 6 daily energy.
	UpgradeEnergy(cross(cur))
	UpgradeEnergy(cross(cur))
	eq(t, "max stamina", int64(villagers[alice].maxEnergy()), staminaMax+50)
	mustAbort(t, "at maximum", func() { UpgradeEnergy(cross(cur)) })
	eq(t, "supply conserved after treasury upgrades", TotalSupply(), supplyBefore)

	// Fertilize a growing crop: costs 6 HEARTH, slashes grow time 60%, boosts yield +35%.
	settle(alice)
	fx, fy := farmTile(alice, 0)
	give(alice, Bundle{Gold: 10, Food: 10})
	supplyBefore = TotalSupply()
	BuyPlot(cross(cur), fx, fy)
	Plant(cross(cur), "wheat", fx, fy)
	p := islands[alice].plotAt(fx, fy)
	readyBefore := p.ReadyAt
	Fertilize(cross(cur), fx, fy)
	if !p.Fertilized || !p.ReadyAt.Before(readyBefore) {
		t.Fatal("Fertilize did not mark crop fertilized or shorten grow time")
	}
	mustAbort(t, "already fertilized", func() { Fertilize(cross(cur), fx, fy) })
	eq(t, "supply conserved after fertilize", TotalSupply(), supplyBefore)
	noNegatives(t)
}

func TestChopTreeAndMineIron(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")

	// Find walkable tile next to a forest tree and chop it!
	tx, ty := findTile(func(x, y int) bool { return terrainAt(x, y) == TForest && walkable(terrainAt(x+1, y)) })
	place(alice, tx+1, ty)
	woodBefore := villagers[alice].Res[Wood]
	got := Chop(cross(cur), tx, ty)
	if got <= 0 || villagers[alice].Res[Wood] != woodBefore+got {
		t.Fatal("Chop did not add wood to inventory")
	}
	eq(t, "fresh stump stage 0", int64(treeStage(tx, ty, time.Now())), 0)
	mustAbort(t, "regrowing", func() { Chop(cross(cur), tx, ty) })

	// After 1h10m it becomes a young sapling (stage 1); after 2h+ it's a full tree (stage 2).
	skip(70 * time.Minute)
	eq(t, "sapling stage 1", int64(treeStage(tx, ty, time.Now())), 1)
	skip(60 * time.Minute)
	eq(t, "regrown tree stage 2", int64(treeStage(tx, ty, time.Now())), 2)

	// Find walkable tile next to a mountain and mine Stone + Iron!
	mx, my := findTile(func(x, y int) bool { return terrainAt(x, y) == TMountain && walkable(terrainAt(x+1, y)) })
	place(alice, mx+1, my)
	testing.SetRealm(testing.NewUserRealm(alice))
	st, ir := Mine(cross(cur), mx, my)
	if st <= 0 || ir < 3 || villagers[alice].Iron != ir {
		t.Fatalf("Mine failed: stone=%d iron=%d", st, ir)
	}
	if !rockMined(mx, my, time.Now()) {
		t.Fatal("mountain should be marked mined")
	}
	mustAbort(t, "regenerating", func() { Mine(cross(cur), mx, my) })
	noNegatives(t)
}

func TestCraftPartsToolsAndManor(cur realm, t *testing.T) {
	reset()
	hx, hy := homeTile()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 300, Stone: 300, Food: 100, Gold: 300})
	villagers[alice].Iron = 50

	// Craft planks (3w -> 2), bricks (3s -> 2), nails (2i+1w -> 4).
	eq(t, "crafted planks", Craft(cross(cur), "planks", 10), 20)
	eq(t, "crafted bricks", Craft(cross(cur), "bricks", 10), 20)
	eq(t, "crafted nails", Craft(cross(cur), "nails", 6), 24)
	mustAbort(t, "unknown part", func() { Craft(cross(cur), "glass", 1) })

	// Upgrade Axe through all 4 tiers: Wooden -> Stone -> Iron -> Golden!
	eq(t, "wooden axe", int64(CraftTool(cross(cur), "axe")), 1)
	eq(t, "stone axe", int64(CraftTool(cross(cur), "axe")), 2)
	eq(t, "iron axe", int64(CraftTool(cross(cur), "axe")), 3)
	// Golden needs Mason (200 rep); Alice has 10+20+30 = 60 rep so far.
	mustAbort(t, "rank Mason", func() { CraftTool(cross(cur), "axe") })
	addRep(villagers[alice], 150)
	eq(t, "golden axe", int64(CraftTool(cross(cur), "axe")), 4)
	mustAbort(t, "already Golden", func() { CraftTool(cross(cur), "axe") })
	eq(t, "golden axe boost +110%", toolBoostForJob(villagers[alice], Woodcutting), 110)

	// Verify Golden tool blade colour (#ffd700) appears in tiered avatar SVG!
	av := avatarSVGTiered(villagers[alice].Look, avatarToolTier(villagers[alice]))
	wellFormed(t, "golden axe avatar", av)
	if !strings.Contains(av, "#ffd700") {
		t.Fatal("Golden Axe blade colour #ffd700 missing from avatar SVG")
	}

	// DeliverPart: craft extra planks so Alice has 28 planks, test over-delivery guard,
	// then complete House (40w, 10s) using 14 planks + 4 bricks!
	Craft(cross(cur), "planks", 10)
	siteID := Propose(cross(cur), "House", hx+1, hy)
	mustAbort(t, "at most", func() { DeliverPart(cross(cur), siteID, "planks", 20) })
	DeliverPart(cross(cur), siteID, "planks", 14) // caps cleanly at 40 wood needed (maxQty=14)
	DeliverPart(cross(cur), siteID, "bricks", 4)  // completes the 10 stone needed -> House built!
	if len(sites) != 0 || !hasBuilt(House) {
		t.Fatal("DeliverPart should have completed the House")
	}

	// Upgrade finished House #1 into a Stone Manor (+4 extra pop + manor SVG!).
	popBefore := population()
	Craft(cross(cur), "planks", 5)
	Craft(cross(cur), "bricks", 5)
	UpgradeHouse(cross(cur), 1)
	eq(t, "manor population boost", population(), popBefore+4)
	mustAbort(t, "already a Stone Manor", func() { UpgradeHouse(cross(cur), 1) })
	svg := mapSVG(time.Now(), hx, hy)
	wellFormed(t, "map with Stone Manor", svg)
	if !strings.Contains(svg, `href="#manor"`) {
		t.Fatal("Stone Manor sprite missing from map SVG")
	}
	noNegatives(t)
}

func TestCraftAndBankPages(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	craft := Render("craft")
	mustHave(t, craft, "# ⚒️ Hearthstead Workshop & Forge", "Planks", "Bricks", "Nails", "Golden", `<gno-form exec="Craft">`, `<gno-form exec="DeliverPart">`, `<gno-form exec="UpgradeHouse">`)
	bank := Render("bank")
	mustHave(t, bank, "# 🪙 HEARTH Coin Bank & Growth Upgrades", "Hearthstead Coin", "BuyToken", "ExpandFarm", "UpgradeEnergy", `<gno-form exec="Fertilize">`, `<gno-form exec="Transfer">`)
	wJSON := Render("api/world")
	mustHave(t, wJSON, `"token":{"symbol":"HEARTH"`, `"manors":0`)
	vJSON := Render("api/v/alice")
	mustHave(t, vJSON, `"iron":0`, `"parts":{"planks":0`, `"tools":{"axe":0`)
}

// Per-transaction write gas benchmarks for Phase 6 actions.
func TestTxGas_Chop(cur realm, t *testing.T) {
	reset()
	tx, ty := findTile(func(x, y int) bool { return terrainAt(x, y) == TForest && walkable(terrainAt(x+1, y)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, tx+1, ty)
	Chop(cross(cur), tx, ty)
}

func TestTxGas_Mine(cur realm, t *testing.T) {
	reset()
	mx, my := findTile(func(x, y int) bool { return terrainAt(x, y) == TMountain && walkable(terrainAt(x+1, y)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, mx+1, my)
	Mine(cross(cur), mx, my)
}

func TestTxGas_CraftAndTool(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	Craft(cross(cur), "planks", 2)
	CraftTool(cross(cur), "axe")
}

func TestTxGas_Transfer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	Transfer(cross(cur), bob, 2)
}
