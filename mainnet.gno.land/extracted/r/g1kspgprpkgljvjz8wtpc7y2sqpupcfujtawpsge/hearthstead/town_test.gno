package hearthstead

import (
	"testing"
	"time"
)

// homeTile is open grass in the middle of the world with grass all around,
// so tests can build next to it.
func homeTile() (int, int) {
	return findTile(func(x, y int) bool {
		for dy := -3; dy <= 3; dy++ {
			for dx := -3; dx <= 3; dx++ {
				if !buildableTerrain(terrainAt(x+dx, y+dy)) {
					return false
				}
			}
		}
		return true
	})
}

func TestProposeRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Gold: 100})
	mustAbort(t, "unknown building", func() { Propose(cross(cur), "Castle", hx, hy) })
	mustAbort(t, "needs a Village", func() { Propose(cross(cur), "Windmill", hx, hy) })
	mustAbort(t, "only build within 3 tiles", func() { Propose(cross(cur), "House", hx+4, hy) })
	gold := villagers[alice].Res[Gold]
	id := Propose(cross(cur), "house", hx+1, hy)
	eq(t, "fee paid", villagers[alice].Res[Gold], gold-ProposeFee)
	eq(t, "fee in treasury", treasury[Gold], ProposeFee)
	mustAbort(t, "already a construction site", func() { Propose(cross(cur), "Field", hx+1, hy) })
	if id != 1 || siteAt[key(hx+1, hy)] != 1 {
		t.Fatal("site not recorded")
	}
	Propose(cross(cur), "Well", hx-1, hy)
	mustAbort(t, "already have 2 open sites", func() { Propose(cross(cur), "Field", hx, hy+1) })

	// Spacing: a second well within 6 tiles is refused, for anyone.
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	place(bob, hx, hy)
	mustAbort(t, "already a Well within 6 tiles", func() { Propose(cross(cur), "Well", hx+2, hy+2) })

	// Built tiles are taken.
	buildNow(House, hx, hy+2)
	mustAbort(t, "already built on", func() { Propose(cross(cur), "Field", hx, hy+2) })

	// No gold, no proposal.
	villagers[bob].Res[Gold] = ProposeFee - 1
	mustAbort(t, "proposing costs", func() { Propose(cross(cur), "Field", hx, hy-1) })
	noNegatives(t)
}

func TestPlacementByTerrain(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100})
	// Next to water: houses cannot go on it, bridges must.
	wx, wy := findTile(func(x, y int) bool { return terrainAt(x, y) == TWater && buildableTerrain(terrainAt(x+1, y)) })
	place(alice, wx+1, wy)
	mustAbort(t, "cannot build on water", func() { Propose(cross(cur), "House", wx, wy) })
	mustAbort(t, "bridge must be built on water", func() { Propose(cross(cur), "Bridge", wx+1, wy) })
	Propose(cross(cur), "Bridge", wx, wy)

	// A sawmill needs a forest close by, a quarry a mountain.
	reset()
	Join(cross(cur), "Alice")
	give(alice, Bundle{Gold: 100})
	gx, gy := findTile(func(x, y int) bool {
		return isGrass(x, y) && !nearTerrain(x, y, 2, TForest) && !nearTerrain(x, y, 2, TMountain)
	})
	place(alice, gx, gy)
	mustAbort(t, "sawmill needs a forest", func() { Propose(cross(cur), "Sawmill", gx, gy) })
	mustAbort(t, "quarry needs a mountain", func() { Propose(cross(cur), "Quarry", gx, gy) })
	fx, fy := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 2, TForest) })
	place(alice, fx, fy)
	Propose(cross(cur), "Sawmill", fx, fy)
	mx, my := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 2, TMountain) })
	place(alice, mx, my)
	Propose(cross(cur), "Quarry", mx, my)
}

func TestContributeAndComplete(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	id := Propose(cross(cur), "Well", hx+1, hy) // needs 10 wood, 50 stone
	mustAbort(t, "no open construction site", func() { Contribute(cross(cur), 99, "wood", 1) })
	mustAbort(t, "resource must be", func() { Contribute(cross(cur), id, "iron", 1) })
	mustAbort(t, "amount must be positive", func() { Contribute(cross(cur), id, "wood", 0) })
	mustAbort(t, "needs no more food", func() { Contribute(cross(cur), id, "food", 1) })
	mustAbort(t, "only needs 10 more wood", func() { Contribute(cross(cur), id, "wood", 11) })
	mustAbort(t, "you only have 15 stone", func() { Contribute(cross(cur), id, "stone", 20) })
	Contribute(cross(cur), id, "wood", 10)
	Contribute(cross(cur), id, "stone", 15) // alice: rep 10 + 30 = 40

	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	give(bob, Bundle{Stone: 100})
	Contribute(cross(cur), id, "Stone", 25) // bob: rep 50, from anywhere in the world

	testing.SetRealm(testing.NewUserRealm(carol))
	Join(cross(cur), "Carol")
	Contribute(cross(cur), id, "stone", 10) // carol: rep 20, completes the well

	if len(sites) != 0 || len(buildings) != 1 {
		t.Fatal("well did not complete")
	}
	b := buildings[0]
	if b.Kind != Well || builtAt[key(hx+1, hy)] != b.ID {
		t.Fatal("building not placed")
	}
	if _, still := siteAt[key(hx+1, hy)]; still {
		t.Fatal("site marker left behind")
	}
	if len(b.Top) != 3 || b.Top[0] != bob || b.Top[1] != alice || b.Top[2] != carol {
		t.Fatal("plaque order should be bob, alice, carol")
	}
	eq(t, "alice rep", villagers[alice].Rep, 40)
	mustAbort(t, "no open construction site", func() { Contribute(cross(cur), id, "stone", 1) })
	noNegatives(t)
}

func TestLevelUps(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 1000, Stone: 1000, Food: 1000, Gold: 1000})
	buildNow(House, hx-2, hy-2)
	eq(t, "population", population(), 8)
	id := Propose(cross(cur), "House", hx+1, hy)
	Contribute(cross(cur), id, "wood", 40)
	Contribute(cross(cur), id, "stone", 10) // population 12, but no well yet
	if level != 1 {
		t.Fatal("levelled up without a well")
	}
	id = Propose(cross(cur), "Well", hx-1, hy)
	Contribute(cross(cur), id, "wood", 10)
	Contribute(cross(cur), id, "stone", 50)
	if level != 2 {
		t.Fatalf("expected Village, got level %d", level)
	}
	Propose(cross(cur), "Windmill", hx, hy+1) // unlocked by the Village level
}

func TestAbandonedSite(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	id := Propose(cross(cur), "House", hx+1, hy)
	Contribute(cross(cur), id, "wood", 20)
	skip(AbandonAfter + time.Minute)
	testing.SetRealm(testing.NewUserRealm(alice))
	villagers[alice].Res[Gold] += 10
	Propose(cross(cur), "Field", hx, hy+1) // any action sweeps
	if s, _ := findSite(id); s != nil {
		t.Fatal("stale site not abandoned")
	}
	eq(t, "materials kept in treasury", treasury[Wood], 20)
	Propose(cross(cur), "House", hx+1, hy) // the tile can be used again
}

func TestDailyNeedAndHunger(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	gx, gy := findTile(isGrass)
	place(alice, gx, gy)
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	place(bob, gx, gy)
	give(bob, Bundle{Food: 100})
	eq(t, "founding need", foodNeed(), 8)
	eq(t, "reserve cap", reserveCap(), 30)
	mustAbort(t, "amount must be positive", func() { Feed(cross(cur), 0) })
	mustAbort(t, "you only have", func() { Feed(cross(cur), 10000) })
	// Regression: cannot dump unbounded food to farm infinite gold.
	mustAbort(t, "can only hold", func() { Feed(cross(cur), 50) })

	// Feed 16 food: 8 covers today, 8 fills the reserve (covers 1 lean day).
	Feed(cross(cur), 16) // bonus 1 gold tomorrow
	eq(t, "fed today", fedToday, 8)
	eq(t, "granary reserve", granaryReserve, 8)
	gold := villagers[bob].Res[Gold]
	skip(24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(bob))
	StartJob(cross(cur), "farming") // rolls day 1 -> day 2
	eq(t, "feeder bonus", villagers[bob].Res[Gold], gold+1)
	if isHungry(time.Now()) {
		t.Fatal("fed town should not be hungry")
	}

	// Day 2: nobody feeds, but the 8-food reserve saves the town on day 3.
	skip(24 * time.Hour)
	if effectivelyHungry(time.Now()) {
		t.Fatal("reserve should prevent effective hunger before rollDay")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Collect(cross(cur)) // rolls day 2 -> day 3, consuming the 8-food reserve
	eq(t, "reserve consumed", granaryReserve, 0)
	if isHungry(time.Now()) {
		t.Fatal("reserve should have kept day 3 fed")
	}

	// Day 3: nobody feeds and reserve is empty -> day 4 is hungry (80% yield).
	skip(24 * time.Hour)
	if !effectivelyHungry(time.Now()) {
		t.Fatal("unfed town with empty reserve should be effectively hungry")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	StartJob(cross(cur), "farming")
	if !isHungry(time.Now()) {
		t.Fatal("unfed town should be hungry")
	}
	v, _ := GetVillager(alice)
	full := jobs[Farming].Base * seasonPct(Farming, v.JobStart) / 100
	// Regression: collecting after midnight keeps the penalty of the start day.
	skip(24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	Collect(cross(cur))
	v, _ = GetVillager(alice)
	eq(t, "hungry yield", v.Res[Food]-StartBundle[Food], full*80/100)

	// Fill granary + reserve completely, then verify further feeding is rejected.
	testing.SetRealm(testing.NewUserRealm(bob))
	give(bob, Bundle{Food: 200})
	room := feedRoom()
	Feed(cross(cur), room)
	mustAbort(t, "granary and reserve are full", func() { Feed(cross(cur), 1) })
	noNegatives(t)
}

func TestWalkingBlocksActions(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 200, Stone: 200, Food: 200, Gold: 100})
	buildNow(Tavern, hx+3, hy)
	buildNow(Chapel, hx+3, hy+1)
	id := Propose(cross(cur), "House", hx+1, hy)

	// Walk toward the tavern/chapel: while walking, Propose and FillOrder must fail,
	// and Contribute must NOT grant the Chapel +10% reputation bonus.
	Travel(cross(cur), hx+2, hy)
	mustAbort(t, "still walking", func() { Propose(cross(cur), "Field", hx+2, hy+1) })
	mustAbort(t, "still walking", func() { FillOrder(cross(cur)) })
	repBefore := villagers[alice].Rep
	Contribute(cross(cur), id, "wood", 10)
	eq(t, "no chapel bonus while walking", villagers[alice].Rep-repBefore, 10)

	// After arriving, Chapel bonus applies and Tavern delivery works.
	skip(2 * TravelPerTile)
	testing.SetRealm(testing.NewUserRealm(alice))
	repBefore = villagers[alice].Rep
	Contribute(cross(cur), id, "wood", 10)
	eq(t, "chapel bonus after arrival", villagers[alice].Rep-repBefore, 11)
	FillOrder(cross(cur))
	noNegatives(t)
}

func TestSpatialChunkAndLeaderboardInvariants(cur realm, t *testing.T) {
	reset()
	hx, hy := homeTile()
	// Place buildings across multiple 16x16 chunks and compare countNear against linear scan.
	buildNow(House, hx, hy)
	buildNow(House, hx+5, hy)
	buildNow(House, hx+25, hy+20)
	eq(t, "chunk countNear local", int64(countNear(House, hx, hy, 6)), 2)
	eq(t, "chunk countNear far", int64(countNear(House, hx+25, hy+20, 6)), 1)

	// Test O(1) topBoard ordering & tie-breaking (earlier arrival wins ties).
	for i, a := range []address{alice, bob, carol, dave} {
		testing.SetRealm(testing.NewUserRealm(a))
		Join(cross(cur), "User"+itoa(i))
		place(a, hx, hy)
		give(a, Bundle{Wood: 100, Stone: 100, Gold: 50})
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Propose(cross(cur), "Well", hx+1, hy) // needs 10w 50s
	Contribute(cross(cur), id, "wood", 10)      // alice rep 10
	testing.SetRealm(testing.NewUserRealm(carol))
	Contribute(cross(cur), id, "stone", 20) // carol rep 40
	testing.SetRealm(testing.NewUserRealm(bob))
	Contribute(cross(cur), id, "stone", 20) // bob rep 40 (arrived before carol!)
	testing.SetRealm(testing.NewUserRealm(dave))
	Contribute(cross(cur), id, "stone", 10) // dave rep 20, completes Well

	top := topVillagers(4)
	if len(top) != 4 || top[0].Addr != bob || top[1].Addr != carol || top[2].Addr != dave || top[3].Addr != alice {
		t.Fatalf("unexpected leaderboard order: %s, %s, %s, %s", top[0].Name, top[1].Name, top[2].Name, top[3].Name)
	}
	if len(villagers[carol].Carved) != 1 || len(villagers[bob].Carved) != 1 || len(villagers[dave].Carved) != 1 {
		t.Fatal("carved building index not populated for top 3 contributors")
	}
	noNegatives(t)
}

func TestTavernOrder(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	mustAbort(t, "no tavern yet", func() { FillOrder(cross(cur)) })
	buildNow(Tavern, hx+1, hy)
	o := orderFor(dayOf(time.Now()))
	if o.ResA == o.ResB || o.ResA == Gold || o.ResB == Gold {
		t.Fatal("bad order resources")
	}
	stock := func(a address) {
		villagers[a].Res[o.ResA] += o.QtyA
		villagers[a].Res[o.ResB] += o.QtyB
	}
	villagers[alice].Res = Bundle{}
	mustAbort(t, "not have enough", func() { FillOrder(cross(cur)) })
	stock(alice)
	place(alice, hx+10, hy)
	mustAbort(t, "stand within 3 tiles of a tavern", func() { FillOrder(cross(cur)) })
	place(alice, hx, hy)
	FillOrder(cross(cur))
	eq(t, "reward", villagers[alice].Res[Gold], o.Reward)
	eq(t, "rep", villagers[alice].Rep, OrderRep)
	stock(alice)
	mustAbort(t, "already filled", func() { FillOrder(cross(cur)) })
	for _, who := range []address{bob, carol} {
		testing.SetRealm(testing.NewUserRealm(who))
		Join(cross(cur), "V"+who.String()[3:10])
		place(who, hx, hy)
		stock(who)
		FillOrder(cross(cur))
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	Join(cross(cur), "Dave")
	place(dave, hx, hy)
	stock(dave)
	mustAbort(t, "order is filled", func() { FillOrder(cross(cur)) })
	noNegatives(t)
}

func TestOrderShape(t *testing.T) {
	for d := int64(0); d < 300; d++ {
		o := orderFor(d)
		if o.ResA == o.ResB || o.ResA > Food || o.ResB > Food || o.QtyA < 20 || o.QtyA > 60 || o.QtyB < 10 || o.QtyB > 30 || o.Reward <= 0 {
			t.Fatalf("day %d: bad order", d)
		}
	}
}
