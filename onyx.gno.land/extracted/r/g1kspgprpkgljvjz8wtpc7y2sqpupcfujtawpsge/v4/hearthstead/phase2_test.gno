package hearthstead

import (
	"strings"
	"testing"
	"time"
)

func TestForageAndDailyEnergy(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")

	// Forest forage gives wood immediately.
	fx, fy := findTile(func(x, y int) bool { return isGrass(x, y) && nearTerrain(x, y, 1, TForest) })
	place(alice, fx, fy)
	woodBefore := villagers[alice].Res[Wood]
	res, amt := Forage(cross(cur))
	if res != "wood" || amt <= 0 {
		t.Fatalf("expected wood from forest forage, got %s %d", res, amt)
	}
	eq(t, "wood increased", villagers[alice].Res[Wood], woodBefore+amt)
	eq(t, "stamina left", int64(villagers[alice].energyLeft(time.Now())), int64(MaxEnergy-ForageStamina))

	// Work until too tired, then foraging must abort.
	for villagers[alice].energyLeft(time.Now()) >= ForageStamina {
		Forage(cross(cur))
	}
	mustAbort(t, "too tired", func() { Forage(cross(cur)) })

	// Next UTC day refreshes energy.
	skip(24 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	eq(t, "refreshed energy", int64(villagers[alice].energyLeft(time.Now())), int64(villagers[alice].staminaCap()))

	// Blocked while walking or working.
	gx, gy := findTile(func(x, y int) bool { return isGrass(x, y) && dist(x, y, fx, fy) == 3 })
	Travel(cross(cur), gx, gy)
	mustAbort(t, "still walking", func() { Forage(cross(cur)) })
	skip(3 * TravelPerTile)
	testing.SetRealm(testing.NewUserRealm(alice))
	StartJob(cross(cur), "farming")
	mustAbort(t, "at work", func() { Forage(cross(cur)) })
	noNegatives(t)
}

func TestRareLandmarksAndBridgeBoost(cur realm, t *testing.T) {
	reset()
	var counts [numLandmarks]int
	for y := 0; y < WorldH; y++ {
		for x := 0; x < WorldW; x++ {
			counts[landmarkAt(x, y)]++
		}
	}
	for l := LAncientOak; l < numLandmarks; l++ {
		if counts[l] == 0 {
			t.Fatalf("world has no landmark %s", landmarkNames[l])
		}
	}

	// Find a walkable tile next to a Gold Vein -> +30% quarrying + bonus gold on Forage and Collect.
	gx, gy := findTile(func(x, y int) bool {
		return walkable(terrainAt(x, y)) && nearLandmark(x, y, 1, LGoldVein)
	})
	if boostPct(Quarrying, gx, gy) < 30 {
		t.Fatal("expected +30% quarrying boost near Gold Vein")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	place(alice, gx, gy)
	// Ensure mountain is adjacent (Gold Vein only spawns on mountain tiles, so nearLandmark implies near mountain).
	goldBefore := villagers[alice].Res[Gold]
	Forage(cross(cur))
	if villagers[alice].Res[Gold] <= goldBefore {
		t.Fatal("foraging near Gold Vein should award bonus gold")
	}
	goldBefore = villagers[alice].Res[Gold]
	StartJob(cross(cur), "quarrying")
	skip(4 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	Collect(cross(cur))
	eq(t, "quarry gold vein bonus", villagers[alice].Res[Gold], goldBefore+2)

	// Bridge fishing boost (+25%).
	wx, wy := findTile(func(x, y int) bool { return terrainAt(x, y) == TWater && !nearLandmark(x, y, 1, LRichShoal) })
	eq(t, "no bridge boost yet", boostPct(Fishing, wx, wy), 0)
	buildNow(Bridge, wx, wy)
	eq(t, "bridge fishing boost", boostPct(Fishing, wx, wy), 25)
}

func TestMarketSwapAndZeroArbitrage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 500, Stone: 500, Food: 500, Gold: 100})

	mustAbort(t, "no market yet", func() { Swap(cross(cur), "wood", "stone", 20) })
	buildNow(Market, hx+2, hy)

	// Out of range or walking fails.
	place(alice, hx+20, hy)
	mustAbort(t, "within 6 tiles of a market", func() { Swap(cross(cur), "wood", "stone", 20) })
	place(alice, hx, hy)

	// Quote matches actual swap and constant product k never decreases.
	kBefore := marketPool[Wood] * marketPool[Stone]
	quote := SwapQuote("wood", "stone", 40)
	if quote <= 0 {
		t.Fatal("expected positive swap quote")
	}
	got := Swap(cross(cur), "wood", "stone", 40)
	eq(t, "swap matches quote", got, quote)
	kAfter := marketPool[Wood] * marketPool[Stone]
	if kAfter < kBefore {
		t.Fatalf("AMM invariant broken: k %d -> %d", kBefore, kAfter)
	}

	// Zero-arbitrage cycle proof: Wood -> Stone -> Food -> Gold -> Wood must strictly lose value.
	startWood := int64(200)
	villagers[alice].Res = Bundle{Wood: startWood}
	supply := TotalSupply()
	s1 := Swap(cross(cur), "wood", "stone", startWood)
	f1 := Swap(cross(cur), "stone", "food", s1)
	g1 := Swap(cross(cur), "food", "gold", f1)
	eq(t, "swapping into gold keeps HEARTH supply", TotalSupply(), supply)
	w2 := Swap(cross(cur), "gold", "wood", g1)
	eq(t, "swapping out of gold keeps HEARTH supply", TotalSupply(), supply)
	if w2 >= startWood {
		t.Fatalf("arbitrage detected: %d wood became %d wood", startWood, w2)
	}
	for r := 0; r < numRes; r++ {
		if marketPool[r] <= 0 {
			t.Fatalf("market pool drained for %s", resNames[r])
		}
	}
	mustAbort(t, "different resources", func() { Swap(cross(cur), "wood", "wood", 10) })
	noNegatives(t)
}

func TestGiveP2P(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	aWood, bWood := villagers[alice].Res[Wood], villagers[bob].Res[Wood]
	Give(cross(cur), "bob", "wood", 12)
	eq(t, "alice sent wood", villagers[alice].Res[Wood], aWood-12)
	eq(t, "bob received wood", villagers[bob].Res[Wood], bWood+12)
	mustAbort(t, "to yourself", func() { Give(cross(cur), "Alice", "wood", 1) })
	mustAbort(t, "nobody named", func() { Give(cross(cur), "Nobody", "wood", 1) })
	mustAbort(t, "only have", func() { Give(cross(cur), "Bob", "wood", 9999) })
	noNegatives(t)
}

func TestFestivalAndTreasuryGrant(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 300, Stone: 300, Food: 300, Gold: 100})

	// Peasant cannot start festival.
	mustAbort(t, "rank Builder", func() { StartFestival(cross(cur)) })

	// Abandon a site so wood goes into treasury, and earn Builder + Mason rep.
	abandoned := Propose(cross(cur), "House", hx+1, hy)
	Contribute(cross(cur), abandoned, "wood", 25)
	skip(AbandonAfter + time.Minute)
	testing.SetRealm(testing.NewUserRealm(alice))

	// Build a well (10w + 50s -> rep 110 -> total 135, Builder rank).
	wID := Propose(cross(cur), "Well", hx-1, hy)
	eq(t, "abandoned wood in treasury", treasury[Wood], 25)
	Contribute(cross(cur), wID, "wood", 10)
	Contribute(cross(cur), wID, "stone", 50)

	// Start festival: treasury has 10 gold from 2 Propose fees, Alice pays remaining 10 gold.
	goldBefore := villagers[alice].Res[Gold]
	StartFestival(cross(cur))
	if !festivalActive(time.Now()) {
		t.Fatal("festival should be active")
	}
	eq(t, "treasury gold used", treasury[Gold], 0)
	eq(t, "host paid shortfall", villagers[alice].Res[Gold], goldBefore-10)
	mustAbort(t, "already underway", func() { StartFestival(cross(cur)) })

	// Festival grants +25% build rep and +25% job yield.
	hID := Propose(cross(cur), "House", hx+1, hy) // +5 gold back into treasury
	repBefore := villagers[alice].Rep
	Contribute(cross(cur), hID, "wood", 12) // base 12 -> 15 with +25% festival
	eq(t, "festival rep bonus", villagers[alice].Rep-repBefore, 15)

	// TreasuryGrant requires Mason (200 rep). Push Alice over 200 rep.
	mustAbort(t, "rank Mason", func() { TreasuryGrant(cross(cur), hID) })
	addRep(villagers[alice], 100)
	repBefore = villagers[alice].Rep
	TreasuryGrant(cross(cur), hID) // pours 25 wood from treasury into House (paid 12 + 25 = 37/40)
	eq(t, "treasury wood drained to site", treasury[Wood], 0)
	eq(t, "steward gets no self-rep", villagers[alice].Rep, repBefore)

	// Festival expires after 24h.
	skip(FestivalDuration + time.Minute)
	if festivalActive(time.Now()) {
		t.Fatal("festival should have expired")
	}
	noNegatives(t)
}

func TestWanderingMerchant(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	m := merchantOffer(time.Now())
	if !inWorld(m.X, m.Y) || !buildableTerrain(terrainAt(m.X, m.Y)) {
		t.Fatalf("merchant camped on unbuildable tile (%d,%d)", m.X, m.Y)
	}
	give(alice, Bundle{Wood: 100, Stone: 100, Food: 100})
	place(alice, 5, 5)
	mustAbort(t, "of the merchant", func() { VisitMerchant(cross(cur)) })

	place(alice, m.X, m.Y)
	goldBefore := villagers[alice].Res[Gold]
	VisitMerchant(cross(cur))
	eq(t, "merchant paid gold", villagers[alice].Res[Gold], goldBefore+m.Gold)
	mustAbort(t, "already traded", func() { VisitMerchant(cross(cur)) })

	// Next season moves the merchant and allows a fresh deal.
	skip(SeasonLength + time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	m2 := merchantOffer(time.Now())
	place(alice, m2.X, m2.Y)
	VisitMerchant(cross(cur))
	noNegatives(t)
}

func TestInterRealmAndJSONAPI(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	buildNow(Market, hx+2, hy)
	id := Propose(cross(cur), "House", hx+1, hy)

	sum := GetTownSummary()
	if sum.Level != 1 || sum.Villagers != 1 || sum.Buildings != 1 || sum.OpenSites != 1 {
		t.Fatalf("bad summary: %+v", sum)
	}
	if b, ok := GetBuilding(1); !ok || b.Kind != Market {
		t.Fatal("GetBuilding failed")
	}
	if b, ok := GetBuildingAt(hx+2, hy); !ok || b.Kind != Market {
		t.Fatal("GetBuildingAt failed")
	}
	if s, ok := GetSite(id); !ok || s.Kind != House {
		t.Fatal("GetSite failed")
	}
	terr, _ := GetTerrain(hx, hy)
	if terr == "" {
		t.Fatal("GetTerrain empty")
	}
	if len(GetLeaderboard(5)) != 1 {
		t.Fatal("GetLeaderboard wrong")
	}
	mx, my := GetMerchantPos()
	if !inWorld(mx, my) {
		t.Fatal("GetMerchantPos outside world")
	}

	// Embeddable SVG avatar & citizen badge.
	av := RenderAvatarSVG("Alice")
	wellFormed(t, "RenderAvatarSVG", av)
	bdg := RenderBadgeSVG("Alice")
	wellFormed(t, "RenderBadgeSVG", bdg)
	if !strings.Contains(bdg, "Alice") || !strings.Contains(bdg, "Peasant") {
		t.Fatal("badge missing name or rank")
	}
	if RenderAvatarSVG("Nobody") != "" || RenderBadgeSVG("<bad>") != "" {
		t.Fatal("invalid names should return empty SVG")
	}

	// Machine-readable JSON API routes.
	wJSON := Render("api/world")
	mustHave(t, wJSON, `"level":1`, `"levelName":"Hamlet"`, `"market":{"open":true`, `"merchant":{`, `"sites":[`, `"leaders":[`)
	vJSON := Render("api/v/alice")
	mustHave(t, vJSON, `"name":"Alice"`, `"energyLeft":100`, `"nearby":{`, `"market":{`, `"merchant":{`)
	tJSON := Render("api/tile/" + itoa(hx+2) + "/" + itoa(hy))
	mustHave(t, tJSON, `"building":{"id":1,"kind":"Market"}`, `"boosts":{`)
	mustHave(t, Render("api/v/<script>"), `"error":"invalid name"`)
	mustHave(t, Render("api/tile/999/999"), `"error":"outside world"`)
}

func TestFullCityLifecycleSimulation(cur realm, t *testing.T) {
	reset()
	hx, hy := homeTile()
	players := []struct {
		addr address
		name string
	}{{alice, "Alice"}, {bob, "Bob"}, {carol, "Carol"}, {dave, "Dave"}}
	for _, p := range players {
		testing.SetRealm(testing.NewUserRealm(p.addr))
		Join(cross(cur), p.name)
		place(p.addr, hx, hy)
		give(p.addr, Bundle{Wood: 2000, Stone: 2000, Food: 2000, Gold: 500})
	}
	// Quick build helper that proposes & completes a building via Alice & Bob.
	buildSite := func(kind string, x, y int) {
		testing.SetRealm(testing.NewUserRealm(alice))
		place(alice, x, y)
		id := Propose(cross(cur), kind, x, y)
		s, _ := findSite(id)
		for r := 0; r < numRes; r++ {
			if s.Need[r] > 0 {
				testing.SetRealm(testing.NewUserRealm(bob))
				Contribute(cross(cur), id, resNames[r], s.Need[r])
			}
		}
	}

	// Hamlet -> Village (pop >= 12 + Well: 2 houses + Well)
	buildSite("House", hx-2, hy-2)
	buildSite("House", hx-1, hy-2)
	buildSite("Well", hx, hy-2)
	eq(t, "reached Village", int64(level), 2)

	// Village -> Town (pop >= 32 + Tavern + Market: 5 more houses + Tavern + Market)
	for i := 0; i < 5; i++ {
		buildSite("House", hx-2+i, hy-1)
	}
	buildSite("Tavern", hx-2, hy+1)
	buildSite("Market", hx+2, hy+1)
	eq(t, "reached Town", int64(level), 3)

	// Town -> City (pop >= 60 + TownHall: 7 more houses + TownHall)
	for i := 0; i < 7; i++ {
		buildSite("House", hx-3+i, hy+2)
	}
	buildSite("Town Hall", hx, hy)
	eq(t, "reached City", int64(level), 4)
	eq(t, "city population", population(), 60)

	// Active festival + market swap + valid city SVG render.
	testing.SetRealm(testing.NewUserRealm(bob))
	StartFestival(cross(cur))
	place(bob, hx+2, hy+1)
	Swap(cross(cur), "wood", "gold", 60)
	wellFormed(t, "City map SVG", mapSVG(time.Now(), hx, hy))
	noNegatives(t)
}

func TestBatchLowFeeActions(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 100, Stone: 100, Food: 100, Gold: 50})

	// ContributeBundle finishes a Well (10 wood + 50 stone) in 1 single tx.
	id := Propose(cross(cur), "Well", hx+1, hy)
	mustAbort(t, "at least one", func() { ContributeBundle(cross(cur), id, 0, 0, 0, 0) })
	mustAbort(t, "cannot be negative", func() { ContributeBundle(cross(cur), id, -1, 0, 0, 0) })
	ContributeBundle(cross(cur), id, 10, 50, 0, 0)
	if len(sites) != 0 || !hasBuilt(Well) {
		t.Fatal("ContributeBundle should complete the Well in one tx")
	}
	eq(t, "bundle rep", villagers[alice].Rep, 110)

	// CollectAndStart collects finished farming and starts next shift in 1 tx.
	StartJob(cross(cur), "farming")
	skip(4 * time.Hour)
	testing.SetRealm(testing.NewUserRealm(alice))
	foodBefore := villagers[alice].Res[Food]
	CollectAndStart(cross(cur), "farming")
	if villagers[alice].Res[Food] <= foodBefore || villagers[alice].Job != Farming || villagers[alice].Jobs != 1 {
		t.Fatal("CollectAndStart did not collect and restart job")
	}
	noNegatives(t)
}

// Per-transaction write gas benchmarks (run with -v -run TestTxGas).
func TestTxGas_Join(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
}

func TestTxGas_Forage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	Forage(cross(cur))
}

func TestTxGas_Travel(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	v, _ := GetVillager(alice)
	tx, ty, _ := nearestWalkableStep(v.X, v.Y, 1, 0)
	Travel(cross(cur), tx, ty)
}

func TestTxGas_ContributeBundle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	give(alice, Bundle{Wood: 100, Stone: 100, Gold: 20})
	id := Propose(cross(cur), "Well", hx+1, hy)
	ContributeBundle(cross(cur), id, 10, 50, 0, 0)
}

func TestTxGas_Swap(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	hx, hy := homeTile()
	place(alice, hx, hy)
	buildNow(Market, hx+1, hy)
	Swap(cross(cur), "wood", "stone", 20)
}

func TestTxGas_Feed(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	Feed(cross(cur), 10)
}

func TestTxGas_Give(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	Join(cross(cur), "Bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	Give(cross(cur), "Bob", "wood", 10)
}

// TestPrintPreview prints PREVIEW|title|svg lines consumed by tools/preview.sh and preview.ps1.
func TestPrintPreview(t *testing.T) {
	reset()
	// Build a hand-arranged showcase town on the open central valley around (64, 65)
	// so auto-roads form a lively plaza and no building sits on trees or water.
	cx, cy := 64, 65
	layout := []struct {
		kind int
		x, y int
	}{
		{TownHall, 64, 63},
		{Tavern, 62, 63},
		{Market, 66, 63},
		{Chapel, 68, 63},
		{Windmill, 60, 64},
		{Field, 59, 65},
		{Field, 60, 65},
		{Well, 64, 65},
		{Statue, 65, 65},
		{House, 62, 65},
		{House, 66, 65},
		{House, 62, 67},
		{House, 66, 67},
		{Sawmill, 68, 66},
	}
	for _, b := range layout {
		buildNow(b.kind, b.x, b.y)
	}
	sites = append(sites, &Site{ID: 1, Kind: House, X: 64, Y: 67, Need: kinds[House].Cost, Paid: Bundle{Wood: 28, Stone: 6}, LastPay: time.Now()})
	// Diverse villagers around the plaza (varied skin, hair, shirts, pants, hats, tools),
	// showcasing idle, working, walking with trail, and chatting with speech bubble!
	nowRef := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	findSeasonNoon := func(want int) time.Time {
		for d := 0; d < 60; d++ {
			cand := nowRef.Add(time.Duration(d) * 24 * time.Hour)
			if seasonAt(cand) == want && weatherFor(cand) == Clear {
				return cand
			}
		}
		return nowRef
	}
	summerDay := findSeasonNoon(Summer)
	autumnDay := findSeasonNoon(Autumn)
	summerNight := summerDay.Add(10 * time.Hour)

	spots := [][2]int{{63, 64}, {65, 64}, {63, 66}, {65, 66}, {61, 65}, {67, 65}, {61, 64}, {67, 64}, {63, 68}, {66, 68}}
	for i, sp := range spots {
		a := chainAddr(500 + i)
		l := Look{
			Skin:      i % numSkins,
			Hair:      i % numHairStyles,
			HairColor: i % numHairColors,
			Shirt:     i % numClothColors,
			Pants:     (i + 3) % numClothColors,
			Hat:       i % numHats,
			Gloves:    i % numGloves,
			Tool:      (i + 1) % numTools,
		}
		v := &Villager{Addr: a, Name: "Hero" + itoa(i), X: sp[0], Y: sp[1], FromX: sp[0], FromY: sp[1], Job: noJob, Look: l}
		if i == 2 {
			v.Job = Woodcutting
			v.JobEnd = time.Date(2099, 1, 1, 0, 0, 0, 0, time.UTC)
		}
		if i == 0 || i == 4 {
			v.LastSaid = "Welcome to Hearthstead!"
			v.LastSaidAt = summerDay.Add(-5 * time.Minute)
		}
		if i == 0 || i == 2 {
			v.Tools[ToolAxe] = 4 // gleaming Golden Axe on the live map!
			v.Look.Tool = 1
		}
		indexVillager(v)
	}
	// Showcase chopped tree stump & regrowing sapling on the west forest edge,
	// plus an upgraded Stone Manor at (62, 65) in Era 4!
	for y := 60; y <= 68; y++ {
		if terrainAt(58, y) == TForest {
			stumps[key(58, y)] = summerDay.Add(100 * time.Minute) // fresh stump
			break
		}
	}
	for y := 60; y <= 68; y++ {
		if terrainAt(57, y) == TForest {
			stumps[key(57, y)] = summerDay.Add(30 * time.Minute) // young sapling
			break
		}
	}

	level = 1
	println("PREVIEW|Era 1 Hamlet, summer day (crops, stumps, speech bubbles, flowing water)|" + mapSVG(summerDay, cx, cy))
	level = 2
	// Refresh speech bubbles & ripe plots for autumn preview
	villagers[chainAddr(500)].LastSaidAt = autumnDay.Add(-5 * time.Minute)
	println("PREVIEW|Era 2 Village, autumn leaves & harvest|" + mapSVG(autumnDay, cx, cy))
	level = 3
	villagers[chainAddr(500)].LastSaidAt = summerNight.Add(-5 * time.Minute)
	println("PREVIEW|Era 3 Town, warm summer night with fireflies|" + mapSVG(summerNight, cx, cy))
	level = 4
	if b := buildingAt(62, 65); b != nil {
		b.Tier = 1 // upgrade Cottage into grand Stone Manor for Royal City!
	}
	festivalStart = summerNight.Add(-time.Hour)
	festivalEnd = summerNight.Add(12 * time.Hour)
	println("PREVIEW|Era 4 Royal City, Stone Manor & festival fireworks|" + mapSVG(summerNight, cx, cy))
	festivalStart = time.Time{}
	festivalEnd = time.Time{}
	println("PREVIEW|World Minimap (128x128)|" + minimapSVG(cx, cy))
	println("PREVIEW|Wardrobe Showcase|" + wardrobeSVG())
}
