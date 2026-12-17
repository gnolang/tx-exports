package hearthstead

import (
	"chain"
	"strings"
	"testing"
	"time"
)

func TestLandRisesFromTheSea(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]

	cell := cellOrder0()
	cx, cy := cell%spanCells, cell/spanCells
	mx, my := cx*CellSize+CellSize/2, cy*CellSize+CellSize/2
	if inWorld(mx, my) || terrainAt(mx, my) != TWater {
		t.Fatal("unclaimed land should still be sea")
	}
	// The old valley looks exactly as it did before any land was claimed.
	before := terrainAt(64, 64)

	mustAbort(t, "send exactly", func() { claimLand(v, chain.Coins{{"ugnot", 5}}, time.Now()) })
	mustAbort(t, "only ugnot", func() { claimLand(v, chain.Coins{{"atom", LandPrice}}, time.Now()) })
	treasuryBefore := treasury[Gold]
	p := claimLand(v, chain.Coins{{"ugnot", LandPrice}}, time.Now())
	if p.CX != cx || p.CY != cy || parcelOf(alice) != p {
		t.Fatal("the first claim takes the first cell")
	}
	if !inWorld(mx, my) {
		t.Fatal("claimed land should be part of the world")
	}
	if t2 := terrainAt(p.CampX, p.CampY); t2 != TGrass && t2 != TFlowers {
		t.Fatal("the camp stands on grass")
	}
	if terrainAt(64, 64) != before {
		t.Fatal("claiming land must not change the old valley's middle")
	}
	eq(t, "land fee funds the town", treasury[Gold]-treasuryBefore, LandGold)
	eq(t, "ugnot received", ugnotIn, LandPrice)
	mustAbort(t, "already have land", func() { claimLand(v, chain.Coins{{"ugnot", LandPrice}}, time.Now()) })

	// A second villager gets the next cell.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	q := settle(bob)
	if q.CX == p.CX && q.CY == p.CY {
		t.Fatal("each villager gets a cell of their own")
	}
	mustHave(t, Render("api/live"), `"land":[[`, `"Alice"`, `"Bob"`)
}

func cellOrder0() int {
	buildCellOrder()
	return cellOrder[0]
}

func TestFarmOnYourOwnLand(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100, Food: 100})
	mustAbort(t, "ClaimLand first", func() { BuyPlot(cross(cur), 64, 64) })
	p := settle(alice)
	x, y := farmTile(alice, 0)
	mustAbort(t, "your camp stands there", func() { BuyPlot(cross(cur), p.CampX, p.CampY) })
	BuyPlot(cross(cur), x, y)
	Plant(cross(cur), "turnip", x, y)
	mustAbort(t, "not ripe", func() { Harvest(cross(cur), x, y) })
	islands[alice].plotAt(x, y).ReadyAt = time.Now().Add(-time.Second)
	n := Harvest(cross(cur), x, y)
	if n <= 0 || islands[alice].Produce[CropTurnip] != n {
		t.Fatal("the harvest goes into the chest")
	}

	// Nobody farms or builds on somebody else's land.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	give(bob, Bundle{Gold: 100, Food: 100, Wood: 50})
	place(bob, x, y+1)
	mustAbort(t, "ClaimLand first", func() { BuyPlot(cross(cur), x+1, y) })
	mustAbort(t, "Alice's land", func() { PlaceBlock(cross(cur), "torch", x+1, y+1) })
}

func TestWaterAFriendsCrops(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100, Food: 100})
	settle(alice)
	x, y := farmTile(alice, 0)
	BuyPlot(cross(cur), x, y)
	Plant(cross(cur), "wheat", x, y)

	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	Visit(cross(cur), "Alice")
	gold := villagers[bob].Res[Gold]
	Water(cross(cur), x, y)
	if !islands[alice].plotAt(x, y).Watered {
		t.Fatal("the crop should be watered")
	}
	eq(t, "neighbourly gold", villagers[bob].Res[Gold]-gold, NeighborWaterGold)
	mustAbort(t, "already watered", func() { Water(cross(cur), x, y) })
}

func TestStaminaSleepAndEat(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	now := time.Now()
	eq(t, "fresh villagers are rested", int64(v.staminaNow(now)), staminaMax)
	spendStamina(v, 90, now)
	eq(t, "spent", int64(v.staminaNow(now)), 10)
	mustAbort(t, "too tired", func() { spendStamina(v, 20, now) })

	mustAbort(t, "ClaimLand first", func() { Sleep(cross(cur)) })
	settle(alice)
	Sleep(cross(cur))
	if v.staminaNow(time.Now()) != v.staminaCap() {
		t.Fatal("sleep should fill stamina up")
	}
	mustAbort(t, "not sleepy", func() { Sleep(cross(cur)) })

	give(alice, Bundle{Food: 50})
	food := v.Res[Food]
	mustAbort(t, "not hungry", func() { Eat(cross(cur), 5) })
	spendStamina(v, 30, time.Now())
	Eat(cross(cur), 5)
	if v.Res[Food] >= food {
		t.Fatal("eating uses food")
	}
	// Stamina comes back by itself over time.
	v.setStamina(0, now.Add(-time.Hour))
	if v.staminaNow(now) != int(time.Hour/staminaRegen) {
		t.Fatal("stamina should regenerate")
	}
}

func TestChestAtCamp(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	mustAbort(t, "ClaimLand first", func() { OpenChest(cross(cur)) })
	settle(alice)
	out := OpenChest(cross(cur))
	if !strings.Contains(out, "Day 1 chest:") {
		t.Fatal("chest should open at camp: " + out)
	}
	mustAbort(t, "already opened", func() { OpenChest(cross(cur)) })
}

func TestDrinkAtWater(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v := villagers[alice]
	now := time.Now()
	spendStamina(v, 50, now)
	// find a dry tile next to water in the valley
	wx, wy := -1, -1
	for y := 1; y < WorldH-1 && wx < 0; y++ {
		for x := 1; x < WorldW-1; x++ {
			if t := terrainAt(x, y); t != TWater && t != TMountain && nearWater(x, y) {
				wx, wy = x, y
				break
			}
		}
	}
	v.X, v.Y = 64, 64
	if !nearWater(64, 64) {
		mustAbort(t, "next to water", func() { Drink(cross(cur)) })
	}
	v.X, v.Y = wx, wy
	before := v.staminaNow(time.Now())
	Drink(cross(cur))
	eq(t, "drinking restores stamina", int64(v.staminaNow(time.Now())), int64(before+drinkGain))
	mustAbort(t, "not thirsty", func() { Drink(cross(cur)) })
}

func TestPlantATree(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	settle(alice)
	x, y := farmTile(alice, 0)
	mustAbort(t, "no sapling", func() { PlantTree(cross(cur), x, y) })
	villagers[alice].Saplings = 1
	PlantTree(cross(cur), x, y)
	eq(t, "sapling used", villagers[alice].Saplings, 0)
	if !isTree(x, y) || treeStage(x, y, time.Now()) != 0 {
		t.Fatal("a planted tree starts as a young sapling")
	}
	mustAbort(t, "no sapling", func() { PlantTree(cross(cur), x, y) })
	villagers[alice].Saplings = 1
	mustAbort(t, "a tree already grows there", func() { PlantTree(cross(cur), x, y) })
	mustAbort(t, "a tree grows there", func() { BuyPlot(cross(cur), x, y) })
	mustAbort(t, "regrowing", func() { Chop(cross(cur), x, y) })
	stumps[key(x, y)] = time.Now().Add(-time.Second)
	if Chop(cross(cur), x, y) <= 0 {
		t.Fatal("a grown planted tree gives wood")
	}
	if !strings.Contains(renderAPILive("Alice", time.Now()), `"planted":[[`) || !strings.Contains(renderAPILive("Alice", time.Now()), `"saplings":`) {
		t.Fatal("planted trees reach the client")
	}
}
