package hearthstead

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// The island grows with its people. The first 128x128 tiles are the old
// valley; around it lies open sea cut into 32x32 cells. When a villager
// claims land, paying LandPrice in GNOT, the next free cell rises out of the
// sea: the coast that ran along it moves outward and the noise that shapes
// the rest of the world fills the new land with grass, forest and hills.
// Your land is yours to farm and build on; your camp stands in its middle,
// where you sleep and keep your chest.

const (
	Span       = 256 // the world can grow to Span x Span tiles
	cellShift  = 5
	CellSize   = 1 << cellShift // 32
	baseCells  = WorldW / CellSize
	spanCells  = Span / CellSize
	LandPrice  = int64(1000000) // 1 GNOT, in ugnot
	LandGold   = int64(50)      // gold the price adds to the town treasury
	coastBand  = 6              // tiles over which land slopes into the sea
	landRise   = 90             // how much higher new land stands than the noise alone
	staminaMax = 100
)

type Parcel struct {
	Owner        address
	CX, CY       int // cell
	CampX, CampY int // camp tile: bedroll, campfire and chest
	At           time.Time
}

var (
	parcels   []*Parcel
	cellOwner = map[int]int{} // cell index -> parcel index + 1
	landOf    = map[address]int{}
	cellOrder []int // cells in the order they rise from the sea
)

func buildCellOrder() {
	if cellOrder != nil {
		return
	}
	// Rings of cells around the old valley, nearest to its middle first.
	var ids, keys []int
	for cy := 0; cy < spanCells; cy++ {
		for cx := 0; cx < spanCells; cx++ {
			if cx < baseCells && cy < baseCells {
				continue
			}
			ring := cx
			if cy > ring {
				ring = cy
			}
			// twice the distance from the valley centre cell, so halves stay whole
			d := abs(2*cx-(baseCells-1)) + abs(2*cy-(baseCells-1))
			ids = append(ids, cy*spanCells+cx)
			keys = append(keys, ring*1000+d)
		}
	}
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0 && keys[j] < keys[j-1]; j-- {
			keys[j], keys[j-1] = keys[j-1], keys[j]
			ids[j], ids[j-1] = ids[j-1], ids[j]
		}
	}
	cellOrder = ids
}


// cellLand reports whether a cell is above the sea: the old valley or claimed land.
func cellLand(cx, cy int) bool {
	if cx < 0 || cy < 0 || cx >= spanCells || cy >= spanCells {
		return false
	}
	if cx < baseCells && cy < baseCells {
		return true
	}
	_, ok := cellOwner[cy*spanCells+cx]
	return ok
}

// coastDistance is how far a tile is from the sea on the sides of its cell
// that face open water (a large number if no side does).
func coastDistance(x, y int) int {
	cx, cy := x>>cellShift, y>>cellShift
	d := 99
	if !cellLand(cx-1, cy) {
		d = minInt(d, x-cx*CellSize)
	}
	if !cellLand(cx+1, cy) {
		d = minInt(d, (cx+1)*CellSize-1-x)
	}
	if !cellLand(cx, cy-1) {
		d = minInt(d, y-cy*CellSize)
	}
	if !cellLand(cx, cy+1) {
		d = minInt(d, (cy+1)*CellSize-1-y)
	}
	return d
}

// parcelAt returns the parcel a tile lies in, or nil for the shared valley.
func parcelAt(x, y int) *Parcel {
	if x < 0 || y < 0 || x >= Span || y >= Span {
		return nil
	}
	i, ok := cellOwner[(y>>cellShift)*spanCells+(x>>cellShift)]
	if !ok {
		return nil
	}
	return parcels[i-1]
}

func parcelOf(a address) *Parcel {
	i, ok := landOf[a]
	if !ok {
		return nil
	}
	return parcels[i-1]
}

// mustOwnTile panics unless (x, y) is on the caller's own land.
func mustOwnTile(v *Villager, x, y int, verb string) {
	p := parcelAt(x, y)
	if p == nil || p.Owner != v.Addr {
		if parcelOf(v.Addr) == nil {
			panic("you need land of your own to " + verb + ": ClaimLand first")
		}
		panic("you can only " + verb + " on your own land")
	}
}

// mustNotTrespass panics if (x, y) lies on somebody else's land.
func mustNotTrespass(v *Villager, x, y int) {
	if p := parcelAt(x, y); p != nil && p.Owner != v.Addr {
		panic("that is " + nameOf(p.Owner) + "'s land")
	}
}

// campSpot finds open grass near the middle of a cell for the camp.
func campSpot(cx, cy int) (int, int) {
	mx, my := cx*CellSize+CellSize/2, cy*CellSize+CellSize/2
	for r := 0; r < CellSize/2-coastBand; r++ {
		for dy := -r; dy <= r; dy++ {
			for dx := -r; dx <= r; dx++ {
				if abs(dx) != r && abs(dy) != r {
					continue
				}
				if t := terrainAt(mx+dx, my+dy); t == TGrass || t == TFlowers {
					return mx + dx, my + dy
				}
			}
		}
	}
	return mx, my
}

// ClaimLand raises the next cell of land out of the sea and makes it yours.
// Send LandPrice ugnot (1 GNOT) with the call; it goes to the realm and adds
// LandGold gold to the town treasury.
func ClaimLand(cur realm) {
	runtime.AssertOriginCall()
	v := mustVillager(caller())
	claimLand(v, unsafe.OriginSend(), time.Now())
}

func claimLand(v *Villager, sent chain.Coins, now time.Time) *Parcel {
	if parcelOf(v.Addr) != nil {
		panic("you already have land")
	}
	for _, c := range sent {
		if c.Denom != "ugnot" {
			panic("only ugnot is accepted")
		}
	}
	if sent.AmountOf("ugnot") != LandPrice {
		panic("send exactly " + i64(LandPrice) + "ugnot (1 GNOT) to claim land")
	}
	buildCellOrder()
	if len(parcels) >= len(cellOrder) {
		panic("the sea is full: no more land can rise")
	}
	cell := cellOrder[len(parcels)]
	cx, cy := cell%spanCells, cell/spanCells
	p := &Parcel{Owner: v.Addr, CX: cx, CY: cy, At: now}
	parcels = append(parcels, p)
	cellOwner[cell] = len(parcels)
	landOf[v.Addr] = len(parcels)
	p.CampX, p.CampY = campSpot(cx, cy)
	ugnotIn += LandPrice
	treasury[Gold] += LandGold
	logEvent(v.Name + "'s land rose from the sea")
	chain.Emit("ClaimLand", "villager", v.Addr.String(), "cx", strconv.Itoa(cx), "cy", strconv.Itoa(cy))
	return p
}

// GoHome takes you straight back to your camp.
func GoHome(cur realm) {
	v := mustVillager(caller())
	p := parcelOf(v.Addr)
	if p == nil {
		panic("you have no land yet: ClaimLand first")
	}
	moveTo(v, p.CampX, p.CampY+1, time.Now())
	chain.Emit("GoHome", "villager", v.Addr.String())
}

// Visit takes you to another villager's camp, to help with their crops.
func Visit(cur realm, name string) {
	v := mustVillager(caller())
	a, ok := byName[lowerStr(name)]
	if !ok {
		panic("no villager is called " + name)
	}
	p := parcelOf(a)
	if p == nil {
		panic(name + " has no land yet")
	}
	moveTo(v, p.CampX+1, p.CampY+1, time.Now())
	chain.Emit("Visit", "villager", v.Addr.String(), "to", a.String())
}

func moveTo(v *Villager, x, y int, now time.Time) {
	if v.Job != noJob {
		panic("you are at work; collect first")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	oldC, newC := chunkOf(v.X, v.Y), chunkOf(x, y)
	v.FromX, v.FromY, v.X, v.Y = x, y, x, y
	v.LastMove = now
	if oldC != newC {
		removeVillagerFromChunk(v.Addr, oldC)
		addVillagerToChunk(v.Addr, newC)
	}
}

// mustBeAtCamp panics unless you stand by your own camp.
func mustBeAtCamp(v *Villager) *Parcel {
	p := parcelOf(v.Addr)
	if p == nil {
		panic("you have no land yet: ClaimLand first")
	}
	if dist(v.X, v.Y, p.CampX, p.CampY) > BuildReach {
		panic("go to your camp first")
	}
	return p
}

// ---------------------------------------------------------------- stamina

// Stamina is spent by work, comes back slowly by itself, quickly when you
// sleep at your camp, and a little with every bite of food.
const (
	staminaRegen  = time.Minute // one point back every minute
	sleepCooldown = 2 * time.Hour // sleep fills you up again
	foodStamina   = 5 // stamina per food eaten
	drinkGain     = 20
	drinkCooldown = 10 * time.Minute
)

func (v *Villager) staminaCap() int {
	// every level in any skill adds stamina, endurance even more
	return staminaMax + 25*v.ExtraEnergy + 4*(v.totalLevel()-numSkills) + 6*(v.level(SkillEnd)-1) + v.wornStat(func(g GearSpec) int { return g.Stamina })
}

func (v *Villager) staminaNow(now time.Time) int {
	if v.StaminaAt.IsZero() {
		return v.staminaCap()
	}
	s := v.Stamina + int(now.Sub(v.StaminaAt)/staminaRegen)
	if s > v.staminaCap() {
		s = v.staminaCap()
	}
	return s
}

func (v *Villager) setStamina(s int, now time.Time) {
	if s > v.staminaCap() {
		s = v.staminaCap()
	}
	v.Stamina, v.StaminaAt = s, now
}

func spendStamina(v *Villager, cost int, now time.Time) {
	s := v.staminaNow(now)
	if s < cost {
		panic("you are too tired (" + strconv.Itoa(s) + "/" + strconv.Itoa(v.staminaCap()) + " stamina): eat, sleep at your camp, or rest a while")
	}
	v.setStamina(s-cost, now)
}

// Sleep at your camp for a big stamina boost, once every few hours.
func Sleep(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	mustBeAtCamp(v)
	if !v.SleptAt.IsZero() && now.Sub(v.SleptAt) < sleepCooldown {
		panic("you are not sleepy yet: try again in " + dur(v.SleptAt.Add(sleepCooldown).Sub(now)))
	}
	v.SleptAt = now
	v.setStamina(v.staminaCap(), now)
	chain.Emit("Sleep", "villager", v.Addr.String())
}

// Eat turns food into stamina.
func Eat(cur realm, food int64) {
	v := mustVillager(caller())
	now := time.Now()
	if food <= 0 || food > 100 {
		panic("eat between 1 and 100 food")
	}
	if v.Res[Food] < food {
		panic("you have only " + i64(v.Res[Food]) + " food")
	}
	room := int64(v.staminaCap() - v.staminaNow(now))
	if room <= 0 {
		panic("you are not hungry")
	}
	if food*foodStamina > room+foodStamina-1 {
		food = (room + foodStamina - 1) / foodStamina
	}
	v.Res[Food] -= food
	v.addMeal(food*FoodKcal, food*FoodProtein, now)
	v.setStamina(v.staminaNow(now)+int(food)*foodStamina, now)
	chain.Emit("Eat", "villager", v.Addr.String(), "food", i64(food))
}

// nearWater reports whether (x, y) is next to open water or a well.
func nearWater(x, y int) bool {
	for dy := -1; dy <= 1; dy++ {
		for dx := -1; dx <= 1; dx++ {
			if terrainAt(x+dx, y+dy) == TWater && worldBlockAt(x+dx, y+dy) == nil {
				return true
			}
			if b := buildingAt(x+dx, y+dy); b != nil && b.Kind == Well {
				return true
			}
		}
	}
	return false
}

// Drink from a river, the sea shore or a well: free stamina, every 20 minutes.
func Drink(cur realm) {
	v := mustVillager(caller())
	now := time.Now()
	if !nearWater(v.X, v.Y) {
		panic("stand next to water or a well to drink")
	}
	if !v.DrankAt.IsZero() && now.Sub(v.DrankAt) < drinkCooldown {
		panic("you are not thirsty yet: try again in " + dur(v.DrankAt.Add(drinkCooldown).Sub(now)))
	}
	v.DrankAt = now
	v.setStamina(v.staminaNow(now)+drinkGain, now)
	chain.Emit("Drink", "villager", v.Addr.String())
}

// landJSON lists the land that has risen, for the game client.
func landJSON() string {
	s := "["
	for i, p := range parcels {
		if i > 0 {
			s += ","
		}
		s += "[" + itoa(p.CX) + "," + itoa(p.CY) + "," + strconv.Quote(nameOf(p.Owner)) + "," + itoa(p.CampX) + "," + itoa(p.CampY) + "]"
	}
	return s + "]"
}

func resetLand() {
	parcels = nil
	cellOwner = map[int]int{}
	landOf = map[address]int{}
}
