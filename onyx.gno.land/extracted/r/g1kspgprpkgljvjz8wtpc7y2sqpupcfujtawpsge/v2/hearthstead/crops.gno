package hearthstead

import (
	"chain"
	"strconv"
	"time"
)

// Farming happens on each villager's own island. The shared valley is for
// gathering and building together; at home you buy plots of soil with gold,
// place them where you like, plant seeds on them and harvest the crops into
// your depot. From the depot you sell produce for gold or cook it into food.
// Friends can sail over and water your crops.

const (
	CropTurnip = iota
	CropWheat
	CropPumpkin
	CropSunberry
	numCrops
)

type CropSpec struct {
	ID        int
	Name      string
	Emoji     string
	SeedRes   int
	SeedCost  int64
	GrowTime  time.Duration
	Units     int64 // produce from one plot before bonuses
	FoodValue int64 // food per unit when cooked
	GoldValue int64 // gold per unit when sold
	Rep       int64
}

var crops = [numCrops]CropSpec{
	{ID: CropTurnip, Name: "turnip", Emoji: "🥕", SeedRes: Food, SeedCost: 3, GrowTime: 10 * time.Minute, Units: 4, FoodValue: 3, GoldValue: 1, Rep: 2},
	{ID: CropWheat, Name: "wheat", Emoji: "🌾", SeedRes: Food, SeedCost: 5, GrowTime: 1 * time.Hour, Units: 6, FoodValue: 4, GoldValue: 1, Rep: 4},
	{ID: CropPumpkin, Name: "pumpkin", Emoji: "🎃", SeedRes: Food, SeedCost: 8, GrowTime: 3 * time.Hour, Units: 3, FoodValue: 16, GoldValue: 4, Rep: 8},
	{ID: CropSunberry, Name: "sunberry", Emoji: "🍒", SeedRes: Gold, SeedCost: 5, GrowTime: 6 * time.Hour, Units: 3, FoodValue: 7, GoldValue: 5, Rep: 15},
}

func cropByName(s string) (CropSpec, bool) {
	for _, c := range crops {
		if equalFold(c.Name, s) {
			return c, true
		}
	}
	return CropSpec{}, false
}

const (
	IsleW             = 14
	IsleH             = 10
	BasePlots         = 8 // plot slots before ExpandFarm
	MaxNeighborWaters = 4 // rewarded waterings of other people's crops per UTC day
	NeighborWaterGold = int64(2)
	NeighborWaterRep  = int64(8)
	MaxDepotLevel     = 4
)

// Island tiles: '~' sea, 's' sand, 'g' grass, 'H' house, 'C' daily chest,
// 'D' depot, 'J' jetty.
// Plots go on grass; you walk on sand, grass and the jetty.
var isleMap = [IsleH]string{
	"~~ssssssssss~~",
	"~ssggggggggss~",
	"ssgHCgggggDgss",
	"sggggggggggggs",
	"sggggggggggggs",
	"sggggggggggggs",
	"sggggggggggggs",
	"~ssggggggggss~",
	"~~sssssssss~~~",
	"~~~~~~J~~~~~~~",
}

const isleJettyX, isleJettyY = 6, 9

// plotCosts is the gold price of your 1st, 2nd, ... plot.
var plotCosts = [BasePlots + 2*MaxExtraPlots]int64{3, 8, 15, 25, 40, 60, 85, 115, 150, 190, 240, 300}

// Depot capacity (total produce units) and upgrade cost, by level.
var depotCap = [MaxDepotLevel + 1]int64{0, 60, 150, 400, 1000}
var depotUpgrade = [MaxDepotLevel + 1]Bundle{Bundle{}, Bundle{}, Bundle{Wood: 40, Stone: 20}, Bundle{Wood: 120, Stone: 80, Gold: 10}, Bundle{Wood: 300, Stone: 200, Gold: 40}}

type Plot struct {
	X, Y       int
	Crop       int // -1 when the soil is empty
	Planted    time.Time
	ReadyAt    time.Time
	Watered    bool
	WaterBy    address
	Fertilized bool
}

type Island struct {
	Owner      address
	Plots      []*Plot
	DepotLevel int
	Produce    [numCrops]int64
	Blocks     []Block
}

var islands = map[address]*Island{}

// islandOf returns a villager's island, creating it on first use.
func islandOf(a address) *Island {
	if is, ok := islands[a]; ok {
		return is
	}
	is := &Island{Owner: a, DepotLevel: 1}
	islands[a] = is
	return is
}

// peekIsland returns a villager's island without creating it (for queries).
func peekIsland(a address) *Island {
	if is, ok := islands[a]; ok {
		return is
	}
	return &Island{Owner: a, DepotLevel: 1}
}

func isleTile(x, y int) byte {
	if x < 0 || y < 0 || x >= IsleW || y >= IsleH {
		return '~'
	}
	return isleMap[y][x]
}

func isleWalkable(x, y int) bool {
	t := isleTile(x, y)
	return t == 's' || t == 'g' || t == 'J'
}

func (is *Island) plotAt(x, y int) *Plot {
	for _, p := range is.Plots {
		if p.X == x && p.Y == y {
			return p
		}
	}
	return nil
}

func (is *Island) stored() int64 {
	var n int64
	for _, u := range is.Produce {
		n += u
	}
	return n
}

func (v *Villager) maxPlots() int { return BasePlots + 2*v.ExtraPlots }

func (v *Villager) onIsland() bool { return v.OnIsle != "" }

// mustBeHome returns your island and panics unless you stand on it.
func mustBeHome(v *Villager) *Island {
	if v.OnIsle != v.Addr {
		panic("go home to your island first")
	}
	return islandOf(v.Addr)
}

// mustBeInValley panics if you are on an island.
func mustBeInValley(v *Villager) {
	if v.onIsland() {
		panic("you are on an island; sail back to the valley first")
	}
}

func mustReachOnIsle(v *Villager, x, y int, verb string) {
	if dist(v.IX, v.IY, x, y) > BuildReach {
		panic("stand within " + strconv.Itoa(BuildReach) + " tiles to " + verb)
	}
}

// plotStage returns 0 (sprout), 1 (growing), or 2 (ripe).
func plotStage(p *Plot, now time.Time) int {
	if !now.Before(p.ReadyAt) {
		return 2
	}
	total := p.ReadyAt.Sub(p.Planted)
	if total <= 0 {
		return 2
	}
	if now.Sub(p.Planted)*2 >= total {
		return 1
	}
	return 0
}

// ---------------------------------------------------------------- travel

func sailTo(v *Villager, isle address, now time.Time) {
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	v.OnIsle = isle
	v.IX, v.IY = isleJettyX, isleJettyY
	v.LastMove = now
}

// GoHome sails to your own island.
func GoHome(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	if v.OnIsle == v.Addr {
		panic("you are already home")
	}
	islandOf(v.Addr)
	sailTo(v, v.Addr, now)
	chain.Emit("GoHome", "villager", v.Addr.String())
}

// Visit sails to another villager's island, where you can water their crops.
func Visit(cur realm, name string) {
	v := mustVillager(caller())
	now := time.Now()
	a, ok := byName[lowerStr(name)]
	if !ok {
		panic("no villager is called " + name)
	}
	if a == v.Addr {
		panic("that is your own island: use GoHome")
	}
	islandOf(a)
	sailTo(v, a, now)
	chain.Emit("Visit", "villager", v.Addr.String(), "island", a.String())
}

// GoValley sails back to the shared valley, where you left it.
func GoValley(cur realm) {
	v := mustVillager(caller())
	if !v.onIsland() {
		panic("you are already in the valley")
	}
	v.OnIsle = ""
	v.LastMove = time.Now()
	chain.Emit("GoValley", "villager", v.Addr.String())
}

// ---------------------------------------------------------------- plots

// nextPlotPrice is the gold your next plot costs, or 0 at your limit.
func nextPlotPrice(v *Villager) int64 {
	n := len(peekIsland(v.Addr).Plots)
	if n >= v.maxPlots() {
		return 0
	}
	return plotCosts[n]
}

// BuyPlot buys a plot of soil for gold (paid to the town treasury) and lays it
// on grass at (x, y) on your island.
func BuyPlot(cur realm, x, y int) {
	v := mustVillager(caller())
	is := mustBeHome(v)
	mustReachOnIsle(v, x, y, "lay soil")
	if isleTile(x, y) != 'g' {
		panic("plots go on grass")
	}
	if is.plotAt(x, y) != nil {
		panic("there is already a plot there")
	}
	if is.blockAt(x, y) >= 0 {
		panic("there is a block there; break it first")
	}
	if len(is.Plots) >= v.maxPlots() {
		panic("you have " + strconv.Itoa(v.maxPlots()) + " plots, your limit; ExpandFarm for more")
	}
	cost := plotCosts[len(is.Plots)]
	if v.Res[Gold] < cost {
		panic("your next plot costs " + i64(cost) + " gold")
	}
	v.Res[Gold] -= cost
	treasury[Gold] += cost // plot fees fund the town
	is.Plots = append(is.Plots, &Plot{X: x, Y: y, Crop: -1})
	chain.Emit("BuyPlot", "villager", v.Addr.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y), "cost", i64(cost))
}

// Plant sows "turnip", "wheat", "pumpkin" or "sunberry" on one of your empty plots.
func Plant(cur realm, crop string, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	c, ok := cropByName(crop)
	if !ok {
		panic("unknown crop: choose turnip, wheat, pumpkin or sunberry")
	}
	is := mustBeHome(v)
	mustReachOnIsle(v, x, y, "plant")
	p := is.plotAt(x, y)
	if p == nil {
		panic("buy a plot there first")
	}
	if p.Crop >= 0 {
		panic("something is already growing there")
	}
	if v.Res[c.SeedRes] < c.SeedCost {
		panic("planting " + c.Name + " costs " + i64(c.SeedCost) + " " + resNames[c.SeedRes])
	}
	v.Res[c.SeedRes] -= c.SeedCost
	grow := c.GrowTime
	if seasonAt(now) == Winter {
		grow = grow * 3 / 2
	}
	watered := weatherFor(now) == Rain
	if watered {
		grow = grow * 60 / 100
	}
	p.Crop, p.Planted, p.ReadyAt = c.ID, now, now.Add(grow)
	taskTick(v, TaskPlant, 1, now)
	p.Watered, p.WaterBy, p.Fertilized = watered, "", false
	chain.Emit("Plant", "villager", v.Addr.String(), "crop", c.Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

// Water a growing crop on the island you are on: it grows 40% faster and
// yields one more. Watering someone else's crop earns gold and reputation.
func Water(cur realm, x, y int) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if !v.onIsland() {
		panic("crops grow on islands: GoHome or Visit someone")
	}
	mustReachOnIsle(v, x, y, "water")
	p := islandOf(v.OnIsle).plotAt(x, y)
	if p == nil || p.Crop < 0 {
		panic("nothing is growing there")
	}
	if p.Watered {
		panic("this crop is already watered")
	}
	if !now.Before(p.ReadyAt) {
		panic("this crop is ripe: harvest it")
	}
	p.ReadyAt = now.Add(p.ReadyAt.Sub(now) * 60 / 100)
	p.Watered = true
	p.WaterBy = v.Addr
	if v.OnIsle != v.Addr {
		taskTick(v, TaskWater, 1, now)
		today := dayOf(now)
		if v.WaterDay != today {
			v.WaterDay = today
			v.WaterRewarded = 0
		}
		if v.WaterRewarded < MaxNeighborWaters {
			v.WaterRewarded++
			v.Res[Gold] += NeighborWaterGold
			addRep(v, NeighborWaterRep)
		}
	}
	chain.Emit("Water", "villager", v.Addr.String(), "island", v.OnIsle.String(), "x", strconv.Itoa(x), "y", strconv.Itoa(y))
}

// harvestUnits is how much a ripe plot gives: the crop's units plus one for
// each of watering, fertilizer, summer, a festival and a good hoe.
func harvestUnits(v *Villager, p *Plot, now time.Time) int64 {
	n := crops[p.Crop].Units
	if p.Watered {
		n++
	}
	if p.Fertilized {
		n++
	}
	switch seasonAt(now) {
	case Summer:
		n++
	case Winter:
		n--
	}
	if festivalActive(now) {
		n++
	}
	if isHungry(now) {
		n--
	}
	n += int64(v.Tools[ToolHoe] / 2)
	if n < 1 {
		n = 1
	}
	return n
}

func harvestPlot(v *Villager, is *Island, p *Plot, now time.Time) int64 {
	c := crops[p.Crop]
	n := harvestUnits(v, p, now)
	if is.stored()+n > depotCap[is.DepotLevel] {
		panic("your depot is full (" + i64(depotCap[is.DepotLevel]) + "): sell, cook or UpgradeDepot")
	}
	is.Produce[c.ID] += n
	addRep(v, c.Rep)
	v.Harvests++
	taskTick(v, TaskHarvest, 1, now)
	p.Crop = -1
	p.Watered, p.WaterBy, p.Fertilized = false, "", false
	return n
}

// Harvest reaps a ripe crop on your island into your depot.
func Harvest(cur realm, x, y int) int64 {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	is := mustBeHome(v)
	mustReachOnIsle(v, x, y, "harvest")
	p := is.plotAt(x, y)
	if p == nil || p.Crop < 0 {
		panic("nothing is growing there")
	}
	if now.Before(p.ReadyAt) {
		panic("not ripe yet: ready in " + dur(p.ReadyAt.Sub(now)))
	}
	c := crops[p.Crop]
	n := harvestPlot(v, is, p, now)
	chain.Emit("Harvest", "villager", v.Addr.String(), "crop", c.Name, "amount", i64(n))
	return n
}

// HarvestAll reaps every ripe crop on your island in one transaction.
func HarvestAll(cur realm) int {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	is := mustBeHome(v)
	count := 0
	for _, p := range is.Plots {
		if p.Crop >= 0 && !now.Before(p.ReadyAt) {
			harvestPlot(v, is, p, now)
			count++
		}
	}
	if count == 0 {
		panic("none of your crops are ripe yet")
	}
	chain.Emit("HarvestAll", "villager", v.Addr.String(), "count", strconv.Itoa(count))
	return count
}

// ---------------------------------------------------------------- depot

func takeProduce(v *Villager, crop string, qty int64) (*Island, CropSpec) {
	c, ok := cropByName(crop)
	if !ok {
		panic("unknown crop: choose turnip, wheat, pumpkin or sunberry")
	}
	is := mustBeHome(v)
	if qty <= 0 {
		panic("amount must be positive")
	}
	if is.Produce[c.ID] < qty {
		panic("your depot has only " + i64(is.Produce[c.ID]) + " " + c.Name)
	}
	is.Produce[c.ID] -= qty
	return is, c
}

// Sell turns produce from your depot into gold.
func Sell(cur realm, crop string, qty int64) int64 {
	v := mustVillager(caller())
	_, c := takeProduce(v, crop, qty)
	gold := qty * c.GoldValue
	v.Res[Gold] += gold
	taskTick(v, TaskSell, qty, time.Now())
	chain.Emit("Sell", "villager", v.Addr.String(), "crop", c.Name, "qty", i64(qty), "gold", i64(gold))
	return gold
}

// Cook turns produce from your depot into food.
func Cook(cur realm, crop string, qty int64) int64 {
	v := mustVillager(caller())
	_, c := takeProduce(v, crop, qty)
	food := qty * c.FoodValue
	v.Res[Food] += food
	chain.Emit("Cook", "villager", v.Addr.String(), "crop", c.Name, "qty", i64(qty), "food", i64(food))
	return food
}

// UpgradeDepot spends wood, stone and gold to store more produce.
func UpgradeDepot(cur realm) {
	v := mustVillager(caller())
	is := mustBeHome(v)
	if is.DepotLevel >= MaxDepotLevel {
		panic("your depot is as big as it gets")
	}
	cost := depotUpgrade[is.DepotLevel+1]
	if !v.Res.Covers(cost) {
		panic("a bigger depot costs " + cost.String())
	}
	for r := 0; r < numRes; r++ {
		v.Res[r] -= cost[r]
	}
	is.DepotLevel++
	chain.Emit("UpgradeDepot", "villager", v.Addr.String(), "level", strconv.Itoa(is.DepotLevel))
}

// growingCrops counts crops growing on every island.
func growingCrops() int {
	n := 0
	for _, is := range islands {
		for _, p := range is.Plots {
			if p.Crop >= 0 {
				n++
			}
		}
	}
	return n
}
