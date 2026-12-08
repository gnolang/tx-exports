package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestIslandTravelAndValleyOnlyGathering(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	vx, vy := villagers[alice].X, villagers[alice].Y
	mustAbort(t, "already in the valley", func() { GoValley(cross(cur)) })
	mustAbort(t, "go home to your island", func() { BuyPlot(cross(cur), 6, 7) })

	GoHome(cross(cur))
	v := villagers[alice]
	if v.OnIsle != alice || v.IX != isleJettyX || v.IY != isleJettyY {
		t.Fatal("GoHome should land you on your jetty")
	}
	mustAbort(t, "already home", func() { GoHome(cross(cur)) })
	// No gathering, jobs or building from an island.
	mustAbort(t, "sail back to the valley", func() { Forage(cross(cur)) })
	mustAbort(t, "sail back to the valley", func() { StartJob(cross(cur), "farming") })
	mustAbort(t, "sail back to the valley", func() { Chop(cross(cur), vx, vy) })
	mustAbort(t, "sail back to the valley", func() { Propose(cross(cur), "House", vx, vy) })

	// Walking on the island stays on the island.
	skip(time.Second)
	testing.SetRealm(testing.NewUserRealm(alice))
	Walk(cross(cur), 6, 5)
	if v.IX != 6 || v.IY != 5 || v.X != vx || v.Y != vy {
		t.Fatal("island walk moved the wrong position")
	}
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 0, 0) }) // sea
	mustAbort(t, "cannot stand there", func() { Walk(cross(cur), 3, 2) }) // house

	GoValley(cross(cur))
	if v.OnIsle != "" || v.X != vx || v.Y != vy {
		t.Fatal("GoValley should return you to where you left the valley")
	}
}

func TestBuyPlotsPlantAndHarvestIntoDepot(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	GoHome(cross(cur))
	// Starting gold (5) buys the first plot (3) but not the second (8).
	BuyPlot(cross(cur), 6, 7)
	eq(t, "gold after first plot", villagers[alice].Res[Gold], 2)
	mustAbort(t, "next plot costs 8 gold", func() { BuyPlot(cross(cur), 5, 7) })
	mustAbort(t, "already a plot", func() { BuyPlot(cross(cur), 6, 7) })
	mustAbort(t, "plots go on grass", func() { BuyPlot(cross(cur), 6, 8) }) // sand
	mustAbort(t, "within 3 tiles", func() { BuyPlot(cross(cur), 6, 2) })    // too far from the jetty
	mustAbort(t, "buy a plot there first", func() { Plant(cross(cur), "turnip", 5, 7) })
	mustAbort(t, "unknown crop", func() { Plant(cross(cur), "dragonfruit", 6, 7) })

	Plant(cross(cur), "turnip", 6, 7)
	mustAbort(t, "already growing", func() { Plant(cross(cur), "wheat", 6, 7) })
	mustAbort(t, "not ripe yet", func() { Harvest(cross(cur), 6, 7) })
	mustAbort(t, "none of your crops are ripe", func() { HarvestAll(cross(cur)) })

	skip(time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	n := Harvest(cross(cur), 6, 7)
	if n < 1 {
		t.Fatal("harvest gave nothing")
	}
	is := islands[alice]
	eq(t, "turnips stored", is.Produce[CropTurnip], n)
	if is.plotAt(6, 7).Crop != -1 {
		t.Fatal("harvest should leave empty soil to plant again")
	}

	// Sell and cook from the depot.
	gold := villagers[alice].Res[Gold]
	eq(t, "sell 1 turnip", Sell(cross(cur), "turnip", 1), crops[CropTurnip].GoldValue)
	eq(t, "gold after selling", villagers[alice].Res[Gold], gold+crops[CropTurnip].GoldValue)
	food := villagers[alice].Res[Food]
	Cook(cross(cur), "turnip", 1)
	eq(t, "food after cooking", villagers[alice].Res[Food], food+crops[CropTurnip].FoodValue)
	mustAbort(t, "has only", func() { Sell(cross(cur), "turnip", 999) })
	mustAbort(t, "has only", func() { Cook(cross(cur), "pumpkin", 1) })

	// The plot limit and the depot both cap a farm.
	give(alice, Bundle{Gold: 5000, Food: 500})
	villagers[alice].IX, villagers[alice].IY = 7, 6
	for i := 1; i < BasePlots; i++ {
		BuyPlot(cross(cur), 3+i, 6) // (4..10, 6)
	}
	mustAbort(t, "your limit", func() { BuyPlot(cross(cur), 4, 7) })
	noNegatives(t)
}

func TestDepotFillsAndUpgrades(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	GoHome(cross(cur))
	is := islands[alice]
	is.Produce[CropWheat] = depotCap[1] - 1
	give(alice, Bundle{Gold: 50, Food: 50})
	BuyPlot(cross(cur), 6, 7)
	Plant(cross(cur), "turnip", 6, 7)
	skip(time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "depot is full", func() { Harvest(cross(cur), 6, 7) })

	mustAbort(t, "bigger depot costs", func() { UpgradeDepot(cross(cur)) })
	give(alice, Bundle{Wood: 1000, Stone: 1000, Gold: 1000})
	UpgradeDepot(cross(cur))
	eq(t, "depot level", int64(is.DepotLevel), 2)
	Harvest(cross(cur), 6, 7)
	UpgradeDepot(cross(cur))
	UpgradeDepot(cross(cur))
	mustAbort(t, "as big as it gets", func() { UpgradeDepot(cross(cur)) })
	noNegatives(t)
}

func TestVisitAndWaterAFriendsCrops(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100, Food: 100})
	GoHome(cross(cur))
	spots := [][2]int{{4, 7}, {5, 7}, {6, 7}, {7, 7}, {8, 7}}
	for _, sp := range spots {
		BuyPlot(cross(cur), sp[0], sp[1])
		Plant(cross(cur), "wheat", sp[0], sp[1])
		islands[alice].plotAt(sp[0], sp[1]).Watered = false // even on a rainy day
	}

	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	mustAbort(t, "crops grow on islands", func() { Water(cross(cur), 6, 7) })
	mustAbort(t, "no villager is called", func() { Visit(cross(cur), "Nobody") })
	mustAbort(t, "your own island", func() { Visit(cross(cur), "Bob") })
	Visit(cross(cur), "alice")
	gold, rep := villagers[bob].Res[Gold], villagers[bob].Rep
	for _, sp := range spots {
		Water(cross(cur), sp[0], sp[1])
	}
	eq(t, "watering reward capped", villagers[bob].Res[Gold]-gold, MaxNeighborWaters*NeighborWaterGold)
	eq(t, "watering rep capped", villagers[bob].Rep-rep, MaxNeighborWaters*NeighborWaterRep)
	mustAbort(t, "already watered", func() { Water(cross(cur), 6, 7) })
	// A visitor can't farm someone else's island.
	mustAbort(t, "go home to your island", func() { Harvest(cross(cur), 6, 7) })
	mustAbort(t, "go home to your island", func() { BuyPlot(cross(cur), 9, 5) })

	// Watered wheat ripens sooner and gives one more.
	skip(40 * time.Minute)
	testing.SetRealm(testing.NewUserRealm(alice))
	n := HarvestAll(cross(cur))
	eq(t, "all five harvested", int64(n), 5)
	if islands[alice].Produce[CropWheat] < 5*(crops[CropWheat].Units-1) {
		t.Fatal("watered wheat should give at least its base units each")
	}
	noNegatives(t)
}

func TestLiveAPIShowsIslands(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	GoHome(cross(cur))
	BuyPlot(cross(cur), 6, 7)
	Plant(cross(cur), "turnip", 6, 7)
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")

	out := Render("api/live/alice")
	mustHave(t, out, `"at":"Alice","ix":6,"iy":9`, `"isle":{"owner":"Alice","depotLevel":1,"depotCap":60`, `"plots":[{"x":6,"y":7,"crop":0`, `"nextPlot":8`)
	// Bob is in the valley and sees his own (empty) island.
	bobOut := Render("api/live/bob")
	mustHave(t, bobOut, `"isle":{"owner":"Bob"`, `"plots":[]`, `"nextPlot":3`)
	if strings.Count(out, "{") != strings.Count(out, "}") {
		t.Fatal("unbalanced JSON")
	}
	// Valley-only actions (Swap, FillOrder, VisitMerchant) must fail while on an island.
	hx, hy := homeTile()
	buildNow(Market, hx, hy)
	buildNow(Tavern, hx+1, hy)
	testing.SetRealm(testing.NewUserRealm(alice))
	mustAbort(t, "on an island", func() { Swap(cross(cur), "wood", "stone", 5) })
	mustAbort(t, "on an island", func() { FillOrder(cross(cur)) })
	mustAbort(t, "on an island", func() { VisitMerchant(cross(cur)) })
}
