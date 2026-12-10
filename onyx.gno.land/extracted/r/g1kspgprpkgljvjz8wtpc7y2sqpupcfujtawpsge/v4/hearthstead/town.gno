package hearthstead

import (
	"chain"
	"strconv"
	"time"
)

// ---------------------------------------------------------------- coordinates

func key(x, y int) int { return y*Span + x }

func coordName(x, y int) string { return strconv.Itoa(x) + "," + strconv.Itoa(y) }

// dist is the Chebyshev distance: diagonal steps count as one.
func dist(x1, y1, x2, y2 int) int {
	dx, dy := abs(x1-x2), abs(y1-y2)
	if dx > dy {
		return dx
	}
	return dy
}

// nearTerrain reports whether terrain t lies within r tiles of (x, y).
func nearTerrain(x, y, r, t int) bool {
	if r == 1 {
		_, mask, _ := scan3x3(x, y)
		return mask&(1<<uint(t)) != 0
	}
	for dy := -r; dy <= r; dy++ {
		for dx := -r; dx <= r; dx++ {
			if terrainAt(x+dx, y+dy) == t {
				return true
			}
		}
	}
	return false
}

// ---------------------------------------------------------------- buildings

const (
	House = iota
	Field
	Well
	Sawmill
	Quarry
	Windmill
	Tavern
	Market
	Bridge
	Chapel
	TownHall
	Statue
	numKinds
)

type Kind struct {
	ID     int
	Name   string
	Cost   Bundle
	Level  int // world level needed
	Radius int // no other of this kind within this many tiles (0: no limit)
	Effect string
}

var kinds = [numKinds]Kind{
	{ID: House, Name: "House", Cost: Bundle{40, 10, 0, 0}, Level: 1, Effect: "+4 population"},
	{ID: Field, Name: "Field", Cost: Bundle{20, 0, 0, 0}, Level: 1, Effect: "+10% food for farmers nearby (up to 4 fields)"},
	{ID: Well, Name: "Well", Cost: Bundle{10, 50, 0, 0}, Level: 1, Radius: 6, Effect: "needed to become a village"},
	{ID: Sawmill, Name: "Sawmill", Cost: Bundle{60, 40, 0, 0}, Level: 1, Radius: 6, Effect: "+25% wood nearby (must stand by a forest)"},
	{ID: Quarry, Name: "Quarry", Cost: Bundle{40, 60, 0, 0}, Level: 1, Radius: 6, Effect: "+25% stone nearby (must stand by a mountain)"},
	{ID: Windmill, Name: "Windmill", Cost: Bundle{80, 60, 20, 0}, Level: 2, Radius: 8, Effect: "+25% food for farmers nearby"},
	{ID: Tavern, Name: "Tavern", Cost: Bundle{120, 80, 50, 0}, Level: 2, Radius: 10, Effect: "serves the daily tavern order"},
	{ID: Market, Name: "Market", Cost: Bundle{100, 100, 0, 20}, Level: 2, Radius: 10, Effect: "+50% gold for traders nearby, unlocks resource Swap exchange"},
	{ID: Bridge, Name: "Bridge", Cost: Bundle{60, 60, 0, 0}, Level: 1, Radius: 2, Effect: "lets villagers walk on water and +25% fishing from the bridge"},
	{ID: Chapel, Name: "Chapel", Cost: Bundle{120, 200, 0, 40}, Level: 3, Radius: 12, Effect: "+10% reputation for givers nearby"},
	{ID: TownHall, Name: "Town Hall", Cost: Bundle{200, 300, 0, 100}, Level: 3, Radius: 16, Effect: "needed to become a city"},
	{ID: Statue, Name: "Statue", Cost: Bundle{50, 150, 0, 60}, Level: 4, Radius: 3, Effect: "honours its top builder"},
}

func kindByName(s string) (Kind, bool) {
	for _, k := range kinds {
		if equalFold(k.Name, s) || equalFold(noSpace(k.Name), s) {
			return k, true
		}
	}
	return Kind{}, false
}

func noSpace(s string) string {
	b := make([]byte, 0, len(s))
	for i := 0; i < len(s); i++ {
		if s[i] != ' ' {
			b = append(b, s[i])
		}
	}
	return string(b)
}

type Building struct {
	ID    int
	Kind  int
	Tier  int // 0=standard, 1=upgraded Manor (for Houses)
	X, Y  int
	Built time.Time
	Top   []address // up to 3 biggest contributors
	Ruin  int       // 1..5 when this was a restored ruin of the old village
}

type Site struct {
	ID      int
	Kind    int
	X, Y    int
	Need    Bundle
	Paid    Bundle
	By      address
	Started time.Time
	LastPay time.Time
	Rep     map[address]int64 // reputation earned on this site, per villager
	Order   []address         // first-contribution order, for stable plaques
	Ruin    int               // 1..5: a ruin of the old village, never abandoned
}

const (
	BuildReach         = 3   // you can only propose within this many tiles of where you stand
	MaxOwnSites        = 2   // open proposals per villager
	MaxSites           = 200 // open sites in the whole world
	ProposeFee   int64 = 5   // gold
	AbandonAfter       = 72 * time.Hour
	FoundingPop  int64 = 4
	BoostRadius        = 6 // buildings boost work within this many tiles
)

var repPerUnit = [numRes]int64{1, 2, 1, 5}

var (
	buildings      []*Building
	chunkBuildings = map[int][]*Building{}
	sites          []*Site
	nextSite       = 1
	builtAt        = map[int]int{} // tile key -> building id
	siteAt         = map[int]int{} // tile key -> site id
	built          [numKinds]int
	manors         int // upgraded Houses (+4 extra population each)
	level          = 1
	treasury       Bundle // fees, cosmetic gold and abandoned materials
)

func indexBuilding(b *Building) {
	buildings = append(buildings, b)
	builtAt[key(b.X, b.Y)] = b.ID
	built[b.Kind]++
	c := chunkOf(b.X, b.Y)
	chunkBuildings[c] = append(chunkBuildings[c], b)
	for _, a := range b.Top {
		if v, ok := villagers[a]; ok {
			v.Carved = append(v.Carved, b.ID)
		}
	}
}

func countBuilt(k int) int { return built[k] }
func hasBuilt(k int) bool  { return built[k] > 0 }

// countNear counts finished buildings of kind k within r tiles of (x, y).
func countNear(k, x, y, r int) int {
	if built[k] == 0 {
		return 0
	}
	cx0, cx1 := (x-r)>>chunkShift, (x+r)>>chunkShift
	cy0, cy1 := (y-r)>>chunkShift, (y+r)>>chunkShift
	if cx0 < 0 {
		cx0 = 0
	}
	if cx1 >= chunkCols {
		cx1 = chunkCols - 1
	}
	if cy0 < 0 {
		cy0 = 0
	}
	if cy1 >= chunkCols {
		cy1 = chunkCols - 1
	}
	n := 0
	for cy := cy0; cy <= cy1; cy++ {
		base := cy * chunkCols
		for cx := cx0; cx <= cx1; cx++ {
			for _, b := range chunkBuildings[base+cx] {
				if b.Kind == k && dist(b.X, b.Y, x, y) <= r {
					n++
				}
			}
		}
	}
	return n
}

// kindNear reports whether a building or site of kind k is within r tiles.
func kindNear(k, x, y, r int) bool {
	if countNear(k, x, y, r) > 0 {
		return true
	}
	for _, s := range sites {
		if s.Kind == k && dist(s.X, s.Y, x, y) <= r {
			return true
		}
	}
	return false
}

func population() int64 { return FoundingPop + 4*int64(built[House]+manors) }

var levelNames = []string{"", "Hamlet", "Village", "Town", "City"}

// levelReady reports whether the world meets the requirements of level l.
func levelReady(l int) bool {
	switch l {
	case 2:
		return population() >= 12 && hasBuilt(Well)
	case 3:
		return population() >= 32 && hasBuilt(Tavern) && hasBuilt(Market)
	case 4:
		return population() >= 60 && hasBuilt(TownHall)
	}
	return false
}

func checkLevel() {
	for level < 4 && levelReady(level+1) {
		level++
		logEvent("Hearthstead is now a " + levelNames[level] + "!")
		chain.Emit("LevelUp", "level", strconv.Itoa(level))
	}
}

func findSite(id int) (*Site, int) {
	for i, s := range sites {
		if s.ID == id {
			return s, i
		}
	}
	return nil, -1
}

func openSitesBy(a address) int {
	n := 0
	for _, s := range sites {
		if s.By == a {
			n++
		}
	}
	return n
}

// sweep abandons sites nobody paid into for AbandonAfter; their materials go to the treasury.
func sweep(now time.Time) {
	keep := sites[:0]
	for _, s := range sites {
		if s.Ruin == 0 && now.Sub(s.LastPay) >= AbandonAfter {
			for r := 0; r < numRes; r++ {
				treasury[r] += s.Paid[r]
			}
			delete(siteAt, key(s.X, s.Y))
			logEvent("The " + kinds[s.Kind].Name + " at " + coordName(s.X, s.Y) + " was abandoned")
			continue
		}
		keep = append(keep, s)
	}
	sites = keep
}

// checkPlacement panics unless kind k may go at (x, y).
func checkPlacement(k Kind, x, y int) {
	if !inWorld(x, y) {
		panic("that is outside the world")
	}
	if onYard(x, y) {
		panic("the training yard is there")
	}
	t := terrainAt(x, y)
	if k.ID == Bridge {
		if t != TWater {
			panic("a bridge must be built on water")
		}
	} else if !buildableTerrain(t) {
		panic("you cannot build on " + terrainNames[t])
	}
	if k.ID == Sawmill && !nearTerrain(x, y, 2, TForest) {
		panic("a sawmill needs a forest within 2 tiles")
	}
	if k.ID == Quarry && !nearTerrain(x, y, 2, TMountain) {
		panic("a quarry needs a mountain within 2 tiles")
	}
	if _, ok := builtAt[key(x, y)]; ok {
		panic(coordName(x, y) + " is already built on")
	}
	if _, ok := siteAt[key(x, y)]; ok {
		panic(coordName(x, y) + " is already a construction site")
	}
	if worldBlocks[key(x, y)] != nil {
		panic(coordName(x, y) + " already has a placed block")
	}
	if k.Radius > 0 && kindNear(k.ID, x, y, k.Radius) {
		panic("there is already a " + k.Name + " within " + strconv.Itoa(k.Radius) + " tiles")
	}
}

// Propose opens a construction site at (x, y), within BuildReach of where
// you stand. It costs ProposeFee gold.
func Propose(cur realm, building string, x, y int) int {
	v := mustVillager(caller())
	mustNotTrespass(v, x, y)
	mustBeInValley(v)
	now := time.Now()
	rollDay(now)
	sweep(now)
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	k, ok := kindByName(building)
	if !ok {
		panic("unknown building")
	}
	if level < k.Level {
		panic(k.Name + " needs a " + levelNames[k.Level])
	}
	if dist(v.X, v.Y, x, y) > BuildReach {
		panic("you can only build within " + strconv.Itoa(BuildReach) + " tiles of where you stand (" + coordName(v.X, v.Y) + ")")
	}
	checkPlacement(k, x, y)
	if openSitesBy(v.Addr) >= MaxOwnSites {
		panic("you already have " + strconv.Itoa(MaxOwnSites) + " open sites: finish one first")
	}
	if len(sites) >= MaxSites {
		panic("the world has too many open sites; help finish one")
	}
	if v.Res[Gold] < ProposeFee {
		panic("proposing costs " + i64(ProposeFee) + " gold")
	}
	v.Res[Gold] -= ProposeFee
	treasury[Gold] += ProposeFee
	s := &Site{ID: nextSite, Kind: k.ID, X: x, Y: y, Need: k.Cost, By: v.Addr, Started: now, LastPay: now, Rep: map[address]int64{}}
	nextSite++
	sites = append(sites, s)
	siteAt[key(x, y)] = s.ID
	logEvent(v.Name + " started a " + k.Name + " at " + coordName(x, y))
	chain.Emit("Propose", "site", strconv.Itoa(s.ID), "kind", k.Name, "x", strconv.Itoa(x), "y", strconv.Itoa(y))
	return s.ID
}

// Contribute gives resources ("wood", "stone", "food" or "gold") to a construction site.
func Contribute(cur realm, site int, resource string, amount int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	sweep(now)
	s, _ := findSite(site)
	if s == nil {
		panic("no open construction site #" + strconv.Itoa(site))
	}
	r, ok := resByName(resource)
	if !ok {
		panic("resource must be wood, stone, food or gold")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	left := s.Need[r] - s.Paid[r]
	if left <= 0 {
		panic("this site needs no more " + resNames[r])
	}
	if amount > left {
		panic("this site only needs " + i64(left) + " more " + resNames[r])
	}
	if v.Res[r] < amount {
		panic("you only have " + i64(v.Res[r]) + " " + resNames[r])
	}
	v.Res[r] -= amount
	v.Given[r] += amount
	s.Paid[r] += amount
	s.LastPay = now
	taskTick(v, TaskGive, amount, now)
	rep := amount * repPerUnit[r]
	if !v.onIsland() && !v.walking(now) && countNear(Chapel, v.X, v.Y, BoostRadius*2) > 0 {
		rep = rep * 110 / 100
	}
	if festivalActive(now) {
		rep = rep * 125 / 100
	}
	addRep(v, rep)
	if _, seen := s.Rep[v.Addr]; !seen {
		s.Order = append(s.Order, v.Addr)
	}
	s.Rep[v.Addr] += rep
	chain.Emit("Contribute", "site", strconv.Itoa(s.ID), "villager", v.Addr.String(), "resource", resNames[r], "amount", i64(amount))
	if s.Paid.Covers(s.Need) {
		complete(s, now)
	}
}

// ContributeBundle delivers up to all four resources to a construction site in
// one transaction, saving up to 4x in transaction fees.
func ContributeBundle(cur realm, site int, wood, stone, food, gold int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	sweep(now)
	s, _ := findSite(site)
	if s == nil {
		panic("no open construction site #" + strconv.Itoa(site))
	}
	give := Bundle{Wood: wood, Stone: stone, Food: food, Gold: gold}
	var total int64
	for r := 0; r < numRes; r++ {
		if give[r] < 0 {
			panic("amounts cannot be negative")
		}
		if give[r] == 0 {
			continue
		}
		left := s.Need[r] - s.Paid[r]
		if give[r] > left {
			panic("this site only needs " + i64(left) + " more " + resNames[r])
		}
		if v.Res[r] < give[r] {
			panic("you only have " + i64(v.Res[r]) + " " + resNames[r])
		}
		total += give[r]
	}
	if total == 0 {
		panic("give at least one resource")
	}
	nearChapel := !v.onIsland() && !v.walking(now) && countNear(Chapel, v.X, v.Y, BoostRadius*2) > 0
	fest := festivalActive(now)
	var repTotal int64
	for r := 0; r < numRes; r++ {
		if give[r] == 0 {
			continue
		}
		v.Res[r] -= give[r]
		v.Given[r] += give[r]
		s.Paid[r] += give[r]
		rep := give[r] * repPerUnit[r]
		if nearChapel {
			rep = rep * 110 / 100
		}
		if fest {
			rep = rep * 125 / 100
		}
		repTotal += rep
	}
	s.LastPay = now
	addRep(v, repTotal)
	taskTick(v, TaskGive, total, now)
	if _, seen := s.Rep[v.Addr]; !seen {
		s.Order = append(s.Order, v.Addr)
	}
	s.Rep[v.Addr] += repTotal
	chain.Emit("ContributeBundle", "site", strconv.Itoa(s.ID), "villager", v.Addr.String(), "total", i64(total))
	if s.Paid.Covers(s.Need) {
		complete(s, now)
	}
}

func complete(s *Site, now time.Time) {
	b := &Building{ID: len(buildings) + 1, Kind: s.Kind, X: s.X, Y: s.Y, Built: now, Top: topContributors(s, 3), Ruin: s.Ruin}
	indexBuilding(b)
	delete(siteAt, key(s.X, s.Y))
	_, i := findSite(s.ID)
	sites = append(sites[:i], sites[i+1:]...)
	logEvent("The " + kinds[s.Kind].Name + " at " + coordName(s.X, s.Y) + " is finished!")
	chain.Emit("Built", "kind", kinds[s.Kind].Name, "x", strconv.Itoa(s.X), "y", strconv.Itoa(s.Y))
	if s.Ruin > 0 {
		unlockPage(s.Ruin-1, topContributors(s, 3), now)
	}
	checkLevel()
}

// topContributors returns up to n villagers by reputation earned on a site,
// ties broken by who gave first.
func topContributors(s *Site, n int) []address {
	list := append([]address(nil), s.Order...)
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && s.Rep[list[j]] > s.Rep[list[j-1]]; j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	if len(list) > n {
		list = list[:n]
	}
	return list
}

// ---------------------------------------------------------------- daily need

var (
	needDay        int64 = -1 // day the granary counter belongs to
	fedToday       int64
	granaryReserve int64 // surplus food stored for lean days
	feeders        []address
	feedBy               = map[address]int64{}
	hungryDay      int64 = -1 // a day on which everyone works at 80%
)

func foodNeed() int64 { return population() * 2 }

func reserveCap() int64 {
	c := foodNeed() * 2
	if c < 30 {
		c = 30
	}
	return c
}

// feedRoomAt returns how much more food today's granary and reserve can accept
// at timestamp now, accounting for an unsettled UTC day rollover.
func feedRoomAt(now time.Time) int64 {
	fed := fedToday
	res := granaryReserve
	if needDay >= 0 && needDay != dayOf(now) {
		// Simulate pending day-end reserve draw without mutating state.
		need := foodNeed()
		if fed < need && res > 0 {
			draw := need - fed
			if draw > res {
				draw = res
			}
			res -= draw
		}
		fed = 0
	}
	needLeft := foodNeed() - fed
	if needLeft < 0 {
		needLeft = 0
	}
	resLeft := reserveCap() - res
	if resLeft < 0 {
		resLeft = 0
	}
	return needLeft + resLeft
}

// feedRoom is how much more food today's granary and reserve can accept after rollDay.
func feedRoom() int64 {
	needLeft := foodNeed() - fedToday
	if needLeft < 0 {
		needLeft = 0
	}
	resLeft := reserveCap() - granaryReserve
	if resLeft < 0 {
		resLeft = 0
	}
	return needLeft + resLeft
}

func isHungry(t time.Time) bool { return hungryDay == dayOf(t) }

// rollDay settles the previous day's need the first time anything happens on a new day.
func rollDay(now time.Time) {
	today := dayOf(now)
	if needDay == today {
		return
	}
	if needDay >= 0 {
		need := foodNeed()
		drawn := int64(0)
		if fedToday < need && granaryReserve > 0 {
			drawn = need - fedToday
			if drawn > granaryReserve {
				drawn = granaryReserve
			}
			granaryReserve -= drawn
			fedToday += drawn
		}
		if fedToday >= need {
			for _, a := range feeders {
				if v, ok := villagers[a]; ok {
					v.Res[Gold] += feedBy[a] / 10
				}
			}
			if drawn > 0 {
				logEvent("The granary reserve fed the town (" + i64(drawn) + " food used)")
			} else {
				logEvent("The town was fed. Feeders were thanked with gold")
			}
		} else {
			hungryDay = needDay + 1
			if hungryDay == today {
				logEvent("The town went hungry: everyone works at 80% today")
			}
		}
	}
	needDay = today
	fedToday = 0
	feeders = nil
	feedBy = map[address]int64{}
}

// Feed gives food to the town granary for today's need (and surplus into the reserve).
func Feed(cur realm, amount int64) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if amount <= 0 {
		panic("amount must be positive")
	}
	if v.Res[Food] < amount {
		panic("you only have " + i64(v.Res[Food]) + " food")
	}
	room := feedRoom()
	if room <= 0 {
		panic("the granary and reserve are full")
	}
	if amount > room {
		panic("the granary can only hold " + i64(room) + " more food today")
	}
	v.Res[Food] -= amount
	v.Given[Food] += amount
	addRep(v, amount)
	forToday := foodNeed() - fedToday
	if forToday < 0 {
		forToday = 0
	}
	if forToday > amount {
		forToday = amount
	}
	fedToday += forToday
	granaryReserve += amount - forToday
	if _, ok := feedBy[v.Addr]; !ok {
		feeders = append(feeders, v.Addr)
	}
	feedBy[v.Addr] += amount
	chain.Emit("Feed", "villager", v.Addr.String(), "amount", i64(amount))
}

// ---------------------------------------------------------------- events

const maxEvents = 12

type Event struct {
	At   time.Time
	Text string
}

var events []Event

func logEvent(text string) {
	events = append(events, Event{At: time.Now(), Text: text})
	if len(events) > maxEvents {
		events = events[len(events)-maxEvents:]
	}
}
