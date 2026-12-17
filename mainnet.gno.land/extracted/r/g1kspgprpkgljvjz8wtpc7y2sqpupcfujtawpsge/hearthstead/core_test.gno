package hearthstead

import (
	"chain"
	"strings"
	"testing"
	"time"
)

// testing.SetRealm must be called in the test function itself, not in a helper.

var (
	alice = chain.PackageAddress("gno.land/r/test/alice")
	bob   = chain.PackageAddress("gno.land/r/test/bob")
	carol = chain.PackageAddress("gno.land/r/test/carol")
	dave  = chain.PackageAddress("gno.land/r/test/dave")
)

func reset() {
	villagers = map[address]*Villager{}
	byName = map[string]address{}
	joinOrder = nil
	chunkVillagers = map[int][]address{}
	walkers = nil
	topBoard = nil
	ugnotIn = 0
	vaultOut = 0
	buildings = nil
	chunkBuildings = map[int][]*Building{}
	sites = nil
	nextSite = 1
	builtAt = map[int]int{}
	siteAt = map[int]int{}
	built = [numKinds]int{}
	manors = 0
	level = 1
	treasury = Bundle{}
	needDay = -1
	fedToday = 0
	granaryReserve = 0
	feeders = nil
	feedBy = map[address]int64{}
	hungryDay = -1
	orderDay = -1
	orderFillers = nil
	marketPool = defaultMarketPool
	marketSwaps = 0
	festivalStart = time.Time{}
	festivalEnd = time.Time{}
	paused = false
	announce = ""
	adminLog = nil
	mutedTill = map[address]time.Time{}
	festivalHost = ""
	festivalCount = 0
	islands = map[address]*Island{}
	worldBlocks = map[int]*WorldBlock{}
	chunkWorldBlocks = map[int][]*WorldBlock{}
	ownValleyBlocks = map[address]int{}
	deepEdits = map[int]int{}
	deepOrder = nil
	deepKills = map[address]int{}
	deepDay = -1
	townChat = nil
	mailboxes = map[address][]ChatMessage{}
	townMotto = ""
	stumps = map[int]time.Time{}
	planted = map[int]bool{}
	minedRocks = map[int]time.Time{}
	events = nil
	sessions = map[address]*Session{}
	sessionOf = map[address]address{}
	resetStory()
	resetLand()
	resetBank()
	resetChronicle()
}

func skip(d time.Duration) { testing.SkipHeights(int64(d/(5*time.Second)) + 1) }

func give(a address, b Bundle) {
	v := villagers[a]
	for i := 0; i < numRes; i++ {
		v.Res[i] += b[i]
	}
}

func place(a address, x, y int) {
	v := villagers[a]
	oldC, newC := chunkOf(v.X, v.Y), chunkOf(x, y)
	if oldC != newC {
		removeVillagerFromChunk(a, oldC)
		addVillagerToChunk(a, newC)
	}
	v.X, v.Y, v.FromX, v.FromY = x, y, x, y
	v.ArriveAt = time.Time{}
}

// findTile searches outward from the centre of the world for a tile where f holds.
func findTile(f func(x, y int) bool) (int, int) {
	cx, cy := WorldW/2, WorldH/2
	for r := 0; r < WorldW/2; r++ {
		for dy := -r; dy <= r; dy++ {
			for dx := -r; dx <= r; dx++ {
				if (abs(dx) == r || abs(dy) == r) && inWorld(cx+dx, cy+dy) && f(cx+dx, cy+dy) {
					return cx + dx, cy + dy
				}
			}
		}
	}
	panic("no such tile in the world")
}

func isGrass(x, y int) bool { return terrainAt(x, y) == TGrass }

// buildNow puts a finished building on the map directly, for setting up tests.
func buildNow(k, x, y int) {
	b := &Building{ID: len(buildings) + 1, Kind: k, X: x, Y: y, Built: time.Now()}
	indexBuilding(b)
}

func mustAbort(t *testing.T, want string, f func()) {
	t.Helper()
	var got any
	func() {
		defer func() {
			if r := recover(); r != nil {
				got = r
			}
		}()
		got = revive(f)
	}()
	if got == nil {
		t.Fatalf("expected a panic containing %q, got none", want)
	}
	msg := ""
	switch v := got.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	}
	if !strings.Contains(msg, want) {
		t.Fatalf("panic %q, want %q", msg, want)
	}
}

func eq(t *testing.T, what string, got, want int64) {
	t.Helper()
	if got != want {
		t.Fatalf("%s: got %d, want %d", what, got, want)
	}
}

func noNegatives(t *testing.T) {
	t.Helper()
	for _, v := range villagers {
		for r := 0; r < numRes; r++ {
			if v.Res[r] < 0 {
				t.Fatalf("%s has negative %s", v.Name, resNames[r])
			}
		}
	}
	for _, s := range sites {
		for r := 0; r < numRes; r++ {
			if s.Paid[r] > s.Need[r] {
				t.Fatalf("site %d overpaid", s.ID)
			}
		}
	}
}

func TestJoinAndNames(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v, ok := GetVillager(alice)
	if !ok || v.Name != "Alice" || v.Res != StartBundle {
		t.Fatal("join did not set up the villager")
	}
	if !walkable(terrainAt(v.X, v.Y)) {
		t.Fatal("spawned on unwalkable ground")
	}
	mustAbort(t, "already live", func() { Join(cross(cur), "Other") })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustAbort(t, "name is taken", func() { Join(cross(cur), "alice") })
	for _, bad := range []string{"ab", "abcdefghijklmnopq", "two words", "<b>x</b>", "", "émile"} {
		mustAbort(t, "name must be", func() { Join(cross(cur), bad) })
	}
	Join(cross(cur), "Bob_the-2nd")
	w, _ := GetVillager(bob)
	if w.X == v.X && w.Y == v.Y {
		t.Fatal("two villagers spawned on the same tile")
	}
	if rankOf(0) != "Peasant" || rankOf(50) != "Builder" || rankOf(599) != "Mason" || rankOf(10000) != "Elder" {
		t.Fatal("ranks wrong")
	}
}

func TestNotAVillager(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(carol))
	mustAbort(t, "Join first", func() { StartJob(cross(cur), "farming") })
	mustAbort(t, "Join first", func() { Collect(cross(cur)) })
	mustAbort(t, "Join first", func() { Travel(cross(cur), 60, 60) })
	mustAbort(t, "Join first", func() { Propose(cross(cur), "House", 60, 60) })
	mustAbort(t, "Join first", func() { Contribute(cross(cur), 1, "wood", 1) })
	mustAbort(t, "Join first", func() { Feed(cross(cur), 1) })
	mustAbort(t, "Join first", func() { FillOrder(cross(cur)) })
	mustAbort(t, "Join first", func() { SetLook(cross(cur), 0, 0, 0, 0, 0, 0, 0, 0) })
	mustAbort(t, "Join first", func() { Forage(cross(cur)) })
	mustAbort(t, "Join first", func() { Swap(cross(cur), "wood", "stone", 10) })
	mustAbort(t, "Join first", func() { Give(cross(cur), "Alice", "wood", 1) })
	mustAbort(t, "Join first", func() { StartFestival(cross(cur)) })
	mustAbort(t, "Join first", func() { TreasuryGrant(cross(cur), 1) })
	mustAbort(t, "Join first", func() { VisitMerchant(cross(cur)) })
	mustAbort(t, "Join first", func() { Plant(cross(cur), "turnip", 64, 64) })
	mustAbort(t, "Join first", func() { Water(cross(cur), 64, 64) })
	mustAbort(t, "Join first", func() { Harvest(cross(cur), 64, 64) })
	mustAbort(t, "Join first", func() { HarvestAll(cross(cur)) })
	mustAbort(t, "Join first", func() { Say(cross(cur), "hi") })
	mustAbort(t, "Join first", func() { Whisper(cross(cur), "Alice", "hi") })
	mustAbort(t, "Join first", func() { SetMotto(cross(cur), "hello") })
	mustAbort(t, "Join first", func() { Transfer(cross(cur), alice, 1) })
	mustAbort(t, "Join first", func() { ExpandFarm(cross(cur)) })
	mustAbort(t, "Join first", func() { UpgradeEnergy(cross(cur)) })
	mustAbort(t, "Join first", func() { Fertilize(cross(cur), 64, 64) })
	mustAbort(t, "Join first", func() { Chop(cross(cur), 64, 64) })
	mustAbort(t, "Join first", func() { Mine(cross(cur), 64, 64) })
	mustAbort(t, "Join first", func() { Craft(cross(cur), "planks", 1) })
	mustAbort(t, "Join first", func() { CraftTool(cross(cur), "axe") })
	mustAbort(t, "Join first", func() { DeliverPart(cross(cur), 1, "planks", 1) })
	mustAbort(t, "Join first", func() { UpgradeHouse(cross(cur), 1) })
}

func TestTravel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	x0, y0 := findTile(isGrass)
	place(alice, x0, y0)
	tx, ty := findTile(func(x, y int) bool { return isGrass(x, y) && dist(x, y, x0, y0) == 3 })
	Travel(cross(cur), tx, ty)
	v, _ := GetVillager(alice)
	if v.X != tx || v.Y != ty || v.FromX != x0 || v.FromY != y0 {
		t.Fatal("travel did not move the villager")
	}
	mustAbort(t, "still walking", func() { StartJob(cross(cur), "farming") })
	mustAbort(t, "still walking", func() { Travel(cross(cur), x0, y0) })
	skip(3 * TravelPerTile)
	testing.SetRealm(testing.NewUserRealm(alice))
	StartJob(cross(cur), "farming") // arrived
	mustAbort(t, "at work", func() { Travel(cross(cur), x0, y0) })

	reset()
	Join(cross(cur), "Alice")
	place(alice, x0, y0)
	wx, wy := findTile(func(x, y int) bool { return terrainAt(x, y) == TWater && dist(x, y, x0, y0) <= MaxTravel })
	mustAbort(t, "cannot stand on water", func() { Travel(cross(cur), wx, wy) })
	mustAbort(t, "outside the world", func() { Travel(cross(cur), -1, 5) })
	mustAbort(t, "already there", func() { Travel(cross(cur), x0, y0) })
	fx, fy := findTile(func(x, y int) bool { return walkable(terrainAt(x, y)) && dist(x, y, x0, y0) > MaxTravel })
	mustAbort(t, "too far", func() { Travel(cross(cur), fx, fy) })
}

func TestJobsNeedTerrain(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	gx, gy := findTile(func(x, y int) bool {
		return isGrass(x, y) && !nearTerrain(x, y, 1, TForest) && !nearTerrain(x, y, 1, TMountain) && !nearTerrain(x, y, 1, TWater)
	})
	place(alice, gx, gy)
	mustAbort(t, "woodcutting needs you to stand within 1 tile of a forest", func() { StartJob(cross(cur), "woodcutting") })
	mustAbort(t, "quarrying needs", func() { StartJob(cross(cur), "quarrying") })
	mustAbort(t, "fishing needs", func() { StartJob(cross(cur), "fishing") })
	mustAbort(t, "unknown job", func() { StartJob(cross(cur), "mining") })
	StartJob(cross(cur), "farming")

	reset()
	Join(cross(cur), "Alice")
	fx, fy := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 1, TForest) })
	place(alice, fx, fy)
	StartJob(cross(cur), "woodcutting")

	reset()
	Join(cross(cur), "Alice")
	sx, sy := findTile(func(x, y int) bool { return terrainAt(x, y) == TSand })
	place(alice, sx, sy)
	mustAbort(t, "farming needs you to stand on grass", func() { StartJob(cross(cur), "farming") })
}

func TestJobCycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	fx, fy := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 1, TForest) })
	place(alice, fx, fy)
	mustAbort(t, "no job running", func() { Collect(cross(cur)) })
	StartJob(cross(cur), "Woodcutting")
	mustAbort(t, "already cutting wood", func() { StartJob(cross(cur), "farming") })
	mustAbort(t, "not done yet", func() { Collect(cross(cur)) })
	v, _ := GetVillager(alice)
	want := jobYield(jobs[Woodcutting], v.JobStart, v.JobHungry, v.X, v.Y)
	skip(4 * time.Hour)
	Collect(cross(cur))
	v, _ = GetVillager(alice)
	eq(t, "wood after job", v.Res[Wood], StartBundle[Wood]+want)
	eq(t, "jobs done", v.Jobs, 1)
	StartJob(cross(cur), "trading")
	skip(8 * time.Hour)
	Collect(cross(cur))
	v, _ = GetVillager(alice)
	if v.Res[Gold] <= StartBundle[Gold] {
		t.Fatal("trading paid no gold")
	}
}

func TestSeasonsAndLocalBoosts(t *testing.T) {
	reset()
	base := time.Unix(0, 0).UTC()
	at := func(s int) time.Time { return base.Add(time.Duration(s)*SeasonLength + time.Hour) }
	if seasonPct(Farming, at(Winter)) != 50 || seasonPct(Farming, at(Summer)) != 125 || seasonPct(Fishing, at(Winter)) != 75 {
		t.Fatal("seasons")
	}
	x, y := 60, 60
	buildNow(Sawmill, x+1, y)
	buildNow(Sawmill, x+2, y)
	buildNow(Sawmill, x+3, y)
	eq(t, "sawmill cap", boostPct(Woodcutting, x, y), 50)
	eq(t, "far away nothing counts", boostPct(Woodcutting, x+40, y), 0)
	buildNow(Market, x, y+1)
	eq(t, "market", boostPct(Trading, x, y), 50)
	eq(t, "market out of range", boostPct(Trading, x+BoostRadius+1, y+1), 0)
	eq(t, "boosted wood", jobYield(jobs[Woodcutting], at(Spring), false, x, y), 36)
	eq(t, "hungry boosted wood", jobYield(jobs[Woodcutting], at(Spring), true, x, y), 28)
}

func TestBuyGold(t *testing.T) {
	reset()
	v := &Villager{Addr: alice, Name: "Alice", Job: noJob}
	villagers[alice] = v
	buyGold(v, chain.Coins{{"ugnot", 1000000}})
	eq(t, "1 GNOT", v.Res[Gold], 50)
	mustAbort(t, "multiple of", func() { buyGold(v, chain.Coins{{"ugnot", 30000}}) })
	mustAbort(t, "send some", func() { buyGold(v, chain.Coins{}) })
	mustAbort(t, "only ugnot", func() { buyGold(v, chain.Coins{{"ugnot", 20000}, {"atom", 1}}) })
	mustAbort(t, "at most", func() { buyGold(v, chain.Coins{{"ugnot", (MaxGoldBuy + 1) * UgnotPerGold}}) })
	eq(t, "unchanged after failures", v.Res[Gold], 50)
}

// settle claims land for a villager (as if they paid 1 GNOT) and stands them
// by their camp.
func settle(a address) *Parcel {
	p := claimLand(villagers[a], chain.Coins{{"ugnot", LandPrice}}, time.Now())
	place(a, p.CampX, p.CampY+1)
	return p
}

// farmTile returns the i-th open grass tile within reach of a villager's camp.
func farmTile(a address, i int) (int, int) {
	p := parcelOf(a)
	n := 0
	for dy := -2; dy <= 2; dy++ {
		for dx := -2; dx <= 2; dx++ {
			x, y := p.CampX+dx, p.CampY+1+dy
			if (x == p.CampX && y == p.CampY) || (dx == 0 && dy == 0) {
				continue
			}
			if t := terrainAt(x, y); (t == TGrass || t == TFlowers) && parcelAt(x, y) == p && !worldSolidAt(x, y) {
				if n == i {
					return x, y
				}
				n++
			}
		}
	}
	panic("not enough grass near the camp")
}

