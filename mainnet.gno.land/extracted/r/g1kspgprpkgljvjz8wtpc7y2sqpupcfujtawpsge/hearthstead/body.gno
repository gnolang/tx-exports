package hearthstead

import (
	"chain"
	"strconv"
	"time"
)

// The body. Three skills grow with training at the village yard: strength
// (more wood and stone from each swing), endurance (more stamina) and agility
// (speed, dodging in a fight). There is no top level: whoever works, trains
// and fights the most grows the strongest. Food counts calories and protein; a body that got its
// protein for the day trains twice as fast. Clothes and armour are crafted and
// worn, and villagers can spar with each other at the yard.

const (
	SkillStr = iota
	SkillEnd
	SkillAgi
	numSkills
)

var skillNames = [numSkills]string{"strength", "endurance", "agility"}

const (
	YardX        = 64 // the training yard, just south of the well
	YardY        = 70
	YardReach    = 2
	TrainStamina = 4
	TrainXP      = 10

	DailyKcal    = 2000 // what a working villager needs in a day
	DailyProtein = 50   // grams; reach it and training counts double
	FullKcal     = 3500 // nobody eats more than this in a day
	FoodKcal     = 100  // one unit of cooked food
	FoodProtein  = 4

	MaxSpars    = 5
	SparStamina = 5
)

// Calories and grams of protein in one unit of raw produce: a turnip, a sheaf
// of wheat, a whole pumpkin, a handful of sunberries.
type nutrition struct{ Kcal, Protein int64 }

var cropFood = [numCrops]nutrition{{56, 2}, {340, 13}, {780, 30}, {85, 1}}

// onYard reports whether (x, y) is part of the training yard, where nothing may be built.
func onYard(x, y int) bool { return absInt(x-YardX) <= 1 && absInt(y-YardY) <= 1 }

func absInt(a int) int {
	if a < 0 {
		return -a
	}
	return a
}

// skillLevel turns experience into a level: 1 to start, each next level costs
// 30 more than the last, so reaching level L takes 15*L*(L-1) experience.
// There is no top level.
func skillLevel(xp int64) int {
	if xp <= 0 {
		return 1
	}
	lv := (1 + isqrt64(1+4*xp/15)) / 2
	for 15*lv*(lv-1) > xp {
		lv--
	}
	for 15*(lv+1)*lv <= xp {
		lv++
	}
	return int(lv)
}

func isqrt64(n int64) int64 {
	if n < 2 {
		return n
	}
	x := n
	y := (x + 1) / 2
	for y < x {
		x = y
		y = (x + n/x) / 2
	}
	return x
}

func (v *Villager) totalLevel() int {
	n := 0
	for s := 0; s < numSkills; s++ {
		n += v.level(s)
	}
	return n
}

// gainXP adds experience from work, fights or training and notes new levels.
func gainXP(v *Villager, s int, xp int64) {
	before := v.level(s)
	v.Skill[s] += xp
	if after := v.level(s); after > before {
		addRep(v, 3)
		logEvent(v.Name + " reached " + skillNames[s] + " " + strconv.Itoa(after))
	}
}

func (v *Villager) level(s int) int { return skillLevel(v.Skill[s]) }

// strPct is the yield bonus from strength, in percent.
func (v *Villager) strPct() int64 { return int64(100 + 3*(v.level(SkillStr)-1)) }

func skillIndex(s string) int {
	for i, n := range skillNames {
		if equalFold(n, s) {
			return i
		}
	}
	panic("train strength, endurance or agility")
}

// ---------------------------------------------------------------- food

func (v *Villager) fedToday(now time.Time) (int64, int64) {
	if v.FedDay != dayOf(now) {
		return 0, 0
	}
	return v.Kcal, v.Protein
}

func (v *Villager) addMeal(kcal, protein int64, now time.Time) {
	if d := dayOf(now); v.FedDay != d {
		v.FedDay, v.Kcal, v.Protein = d, 0, 0
	}
	v.Kcal += kcal
	v.Protein += protein
}

// EatProduce eats raw crops from your camp chest. Wheat and pumpkins are rich
// in protein; turnips and sunberries are light. Calories turn into stamina.
func EatProduce(cur realm, crop string, n int64) int64 {
	v := mustVillager(caller())
	now := time.Now()
	c, ok := cropByName(crop)
	if !ok {
		panic("unknown crop " + strconv.Quote(crop))
	}
	if n <= 0 || n > 20 {
		panic("eat between 1 and 20 at a time")
	}
	is := islandOf(v.Addr)
	if is.Produce[c.ID] < n {
		panic("your chest has only " + i64(is.Produce[c.ID]) + " " + c.Name)
	}
	nu := cropFood[c.ID]
	kcal, _ := v.fedToday(now)
	if left := (FullKcal - kcal) / nu.Kcal; n > left {
		n = left
	}
	if n <= 0 {
		panic("you are full for today")
	}
	is.Produce[c.ID] -= n
	v.addMeal(nu.Kcal*n, nu.Protein*n, now)
	v.setStamina(v.staminaNow(now)+int(nu.Kcal*n/40), now)
	chain.Emit("EatProduce", "villager", v.Addr.String(), "crop", c.Name, "n", i64(n))
	return n
}

// ---------------------------------------------------------------- training

// Train works one skill at the training yard. It costs stamina and gives
// experience, twice as much once you have eaten your protein for the day.
func Train(cur realm, skill string) int64 {
	v := mustVillager(caller())
	now := time.Now()
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if dist(v.X, v.Y, YardX, YardY) > YardReach {
		panic("go to the training yard at " + coordName(YardX, YardY) + " to train")
	}
	s := skillIndex(skill)
	spendStamina(v, TrainStamina, now)
	xp := int64(TrainXP)
	if _, p := v.fedToday(now); p >= DailyProtein {
		xp *= 2
	}
	gainXP(v, s, xp)
	chain.Emit("Train", "villager", v.Addr.String(), "skill", skillNames[s], "xp", i64(xp))
	return xp
}

// ---------------------------------------------------------------- clothes and armour

const (
	SlotHead = iota
	SlotBody
	SlotFeet
	numSlots
)

type GearSpec struct {
	Name    string
	Slot    int
	Cost    Bundle
	Iron    int64
	Armor   int // takes this much off every blow
	Agi     int // counts as extra agility
	Stamina int // more stamina while worn
}

var gearSpecs = []GearSpec{
	{Name: "linen tunic", Slot: SlotBody, Cost: Bundle{Food: 6, Gold: 8}, Armor: 1},
	{Name: "leather jerkin", Slot: SlotBody, Cost: Bundle{Food: 15, Gold: 20}, Armor: 2, Stamina: 10},
	{Name: "iron mail", Slot: SlotBody, Cost: Bundle{Gold: 30}, Iron: 8, Armor: 4, Agi: -1},
	{Name: "leather boots", Slot: SlotFeet, Cost: Bundle{Food: 8, Gold: 12}, Agi: 2},
	{Name: "iron helm", Slot: SlotHead, Cost: Bundle{Gold: 15}, Iron: 5, Armor: 2},
	{Name: "wool hood", Slot: SlotHead, Cost: Bundle{Food: 5, Gold: 6}, Stamina: 5},
}

func gearByName(s string) int {
	for i, g := range gearSpecs {
		if equalFold(g.Name, s) {
			return i
		}
	}
	panic("unknown gear " + strconv.Quote(s))
}

func (v *Villager) owns(g int) bool { return v.Gear&(1<<uint(g)) != 0 }

// worn sums a stat over what you wear.
func (v *Villager) wornStat(f func(GearSpec) int) int {
	n := 0
	for _, w := range v.Worn {
		if w > 0 {
			n += f(gearSpecs[w-1])
		}
	}
	return n
}

func (v *Villager) armor() int { return v.wornStat(func(g GearSpec) int { return g.Armor }) }

func (v *Villager) agility() int {
	return v.level(SkillAgi) + v.wornStat(func(g GearSpec) int { return g.Agi })
}

// CraftGear makes a piece of clothing or armour and puts it on if that slot is free.
func CraftGear(cur realm, name string) {
	v := mustVillager(caller())
	g := gearByName(name)
	spec := gearSpecs[g]
	if v.owns(g) {
		panic("you already have a " + spec.Name)
	}
	if !v.Res.Covers(spec.Cost) || v.Iron < spec.Iron {
		need := spec.Cost.String()
		if spec.Iron > 0 {
			need += " " + i64(spec.Iron) + " iron"
		}
		panic("a " + spec.Name + " needs " + need)
	}
	v.Res = v.Res.Minus(spec.Cost)
	v.Iron -= spec.Iron
	v.Gear |= 1 << uint(g)
	if v.Worn[spec.Slot] == 0 {
		v.Worn[spec.Slot] = g + 1
	}
	chain.Emit("CraftGear", "villager", v.Addr.String(), "gear", spec.Name)
}

// Wear puts on a piece you own, or takes it off if you already wear it.
func Wear(cur realm, name string) {
	v := mustVillager(caller())
	g := gearByName(name)
	if !v.owns(g) {
		panic("you have no " + gearSpecs[g].Name)
	}
	now := time.Now()
	s := v.staminaNow(now)
	slot := gearSpecs[g].Slot
	if v.Worn[slot] == g+1 {
		v.Worn[slot] = 0
	} else {
		v.Worn[slot] = g + 1
	}
	v.setStamina(s, now)
	chain.Emit("Wear", "villager", v.Addr.String(), "gear", gearSpecs[g].Name, "on", jsonBool(v.Worn[slot] == g+1))
}

// ---------------------------------------------------------------- sparring

func (v *Villager) sparsToday(now time.Time) int {
	if v.SparDay != dayOf(now) {
		return 0
	}
	return v.Spars
}

// sparPower is how well you fight: strength hits, endurance lasts, agility
// dodges and armour soaks, plus a roll of luck from 0 to 20.
func sparPower(v *Villager, roll int64) int64 {
	return int64(3*v.level(SkillStr)+2*v.level(SkillEnd)+2*v.agility()+2*v.armor()) + roll
}

// Spar challenges another villager standing at the training yard to a
// friendly bout. Nobody gets hurt; both learn, and the winner earns respect.
func Spar(cur realm, name string) bool {
	v := mustVillager(caller())
	now := time.Now()
	a, ok := lookupVillager(name)
	if !ok {
		panic("no villager called " + strconv.Quote(name))
	}
	o := villagers[a]
	if o == v {
		panic("you cannot spar yourself")
	}
	if v.walking(now) {
		panic("you are still walking: you arrive in " + dur(v.ArriveAt.Sub(now)))
	}
	if dist(v.X, v.Y, YardX, YardY) > YardReach {
		panic("go to the training yard at " + coordName(YardX, YardY) + " to spar")
	}
	if o.walking(now) || dist(o.X, o.Y, YardX, YardY) > YardReach {
		panic(o.Name + " is not at the training yard")
	}
	if v.sparsToday(now) >= MaxSpars {
		panic("you have sparred " + strconv.Itoa(MaxSpars) + " times today; rest")
	}
	spendStamina(v, SparStamina, now)
	if d := dayOf(now); v.SparDay != d {
		v.SparDay, v.Spars = d, 0
	}
	v.Spars++
	seed := int(now.Unix() % 1000003)
	mine := sparPower(v, int64(hash32(seed, v.JoinedIdx, o.JoinedIdx)%21))
	theirs := sparPower(o, int64(hash32(seed, o.JoinedIdx, v.JoinedIdx+7)%21))
	won := mine > theirs
	xp := int64(3)
	if won {
		xp = 6
		v.SparWins++
		addRep(v, 3)
	} else {
		o.SparWins++
	}
	for s := 0; s < numSkills; s++ {
		gainXP(v, s, xp)
	}
	chain.Emit("Spar", "villager", v.Addr.String(), "with", o.Addr.String(), "power", i64(mine), "against", i64(theirs), "won", jsonBool(won))
	return won
}

func bodyJSON(v *Villager, now time.Time) string {
	kcal, protein := v.fedToday(now)
	return `,"skills":` + jsonInts(v.Skill[0], v.Skill[1], v.Skill[2]) + `,"kcal":` + i64(kcal) + `,"protein":` + i64(protein) +
		`,"gear":` + i64(v.Gear) + `,"worn":` + jsonInts(int64(v.Worn[0]), int64(v.Worn[1]), int64(v.Worn[2])) +
		`,"spars":` + itoa(v.sparsToday(now)) + `,"sparWins":` + i64(v.SparWins)
}
