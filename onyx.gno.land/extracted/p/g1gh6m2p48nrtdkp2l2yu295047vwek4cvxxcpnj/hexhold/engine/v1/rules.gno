package engine

import "errors"

// Unit classes. Each class beats the next one: spear > rider > archer > spear.
const (
	Spear = iota
	Rider
	Archer
	NumClasses
)

// Units counts units by class.
type Units [NumClasses]int

// Total is the number of units of all classes.
func (u Units) Total() int { return u[Spear] + u[Rider] + u[Archer] }

// Terrain kinds.
const (
	Plain = iota
	Forest
	Hill
	Mountain // impassable
	Gold     // rich
	Crown    // the centre, worth the most score
)

// Built-in building ids. Added building types get the next free id.
const (
	NoBuilding = iota
	Keep       // the home of a player; cannot be built
	Farm
	Tower
	Barracks
)

// Limits of the game.
const (
	MaxOrders  = 8    // orders per player and epoch
	MaxStack   = 9999 // units of one class on one hex
	MaxRadius  = 12
	MaxPlayers = 64

	StartGold      = 150
	ForfeitPercent = 25 // gold lost by a player who does not reveal

	maxTypes    = 250 // a type id is stored in one byte
	baseIncome  = 2
	goldIncome  = 8
	counterPct  = 50
	minLuck     = 90
	luckSpread  = 21 // luck is minLuck .. minLuck+luckSpread-1
	maxNameSize = 24
)

// UnitType describes a unit. A player picks one type for each class.
type UnitType struct {
	Name    string
	Class   int
	Attack  int
	Defense int
	Cost    int
}

// BuildingType describes a building.
type BuildingType struct {
	Name       string
	Cost       int
	DefensePct int // added to the defenders' strength
	Income     int // gold per epoch
	Barracks   bool
}

// Ruleset is the table of unit and building types of a world. It only grows,
// so a type id means the same thing for as long as the world lives.
type Ruleset struct {
	units     []UnitType
	buildings []BuildingType
}

// NewRuleset returns the built-in types. Unit ids 0, 1 and 2 are the basic
// spear, rider and archer.
func NewRuleset() *Ruleset {
	return &Ruleset{
		units: []UnitType{
			{Name: "Spearman", Class: Spear, Attack: 8, Defense: 12, Cost: 10},
			{Name: "Rider", Class: Rider, Attack: 20, Defense: 12, Cost: 16},
			{Name: "Archer", Class: Archer, Attack: 14, Defense: 10, Cost: 12},
		},
		buildings: []BuildingType{
			{Name: "none"},
			{Name: "Keep", DefensePct: 50, Income: 20, Barracks: true},
			{Name: "Farm", Cost: 60, Income: 6},
			{Name: "Tower", Cost: 80, DefensePct: 50},
			{Name: "Barracks", Cost: 100, Barracks: true},
		},
	}
}

// NumUnits is the number of unit types.
func (rs *Ruleset) NumUnits() int { return len(rs.units) }

// NumBuildings is the number of building ids, including NoBuilding.
func (rs *Ruleset) NumBuildings() int { return len(rs.buildings) }

// Unit returns unit type id.
func (rs *Ruleset) Unit(id int) (UnitType, bool) {
	if id < 0 || id >= len(rs.units) {
		return UnitType{}, false
	}
	return rs.units[id], true
}

// Building returns building type id.
func (rs *Ruleset) Building(id int) (BuildingType, bool) {
	if id < 0 || id >= len(rs.buildings) {
		return BuildingType{}, false
	}
	return rs.buildings[id], true
}

// AddUnit adds a unit type that fits the balance budget and returns its id.
func (rs *Ruleset) AddUnit(u UnitType) (int, error) {
	if err := CheckUnit(u); err != nil {
		return 0, err
	}
	if len(rs.units) >= maxTypes {
		return 0, errors.New("engine: the unit table is full")
	}
	rs.units = append(rs.units, u)
	return len(rs.units) - 1, nil
}

// AddBuilding adds a building type that fits the balance budget and returns
// its id.
func (rs *Ruleset) AddBuilding(b BuildingType) (int, error) {
	if err := CheckBuilding(b); err != nil {
		return 0, err
	}
	if len(rs.buildings) >= maxTypes {
		return 0, errors.New("engine: the building table is full")
	}
	rs.buildings = append(rs.buildings, b)
	return len(rs.buildings) - 1, nil
}

// CheckUnit applies the unit budget: attack + defense may not exceed twice the
// cost, and neither may be below half of it. A new type can trade attack for
// defense but can never be better value than the built-in ones.
func CheckUnit(u UnitType) error {
	switch {
	case !validName(u.Name):
		return errors.New("engine: bad unit name")
	case u.Class < 0 || u.Class >= NumClasses:
		return errors.New("engine: unknown unit class")
	case u.Cost < 8 || u.Cost > 40:
		return errors.New("engine: unit cost must be 8 to 40")
	case u.Attack+u.Defense > 2*u.Cost:
		return errors.New("engine: over budget: attack + defense exceeds 2 x cost")
	case 2*u.Attack < u.Cost || 2*u.Defense < u.Cost:
		return errors.New("engine: attack and defense must each be at least cost / 2")
	}
	return nil
}

// CheckBuilding applies the building budget: defense percent + 10 x income
// (+ 60 for a barracks) may not exceed the cost.
func CheckBuilding(b BuildingType) error {
	if b.DefensePct < 0 || b.DefensePct > 75 || b.Income < 0 || b.Income > 12 {
		return errors.New("engine: building defense must be 0 to 75 and income 0 to 12")
	}
	value := b.DefensePct + 10*b.Income
	if b.Barracks {
		value += 60
	}
	switch {
	case !validName(b.Name):
		return errors.New("engine: bad building name")
	case b.Cost < 40 || b.Cost > 300:
		return errors.New("engine: building cost must be 40 to 300")
	case value == 0:
		return errors.New("engine: a building must do something")
	case value > b.Cost:
		return errors.New("engine: over budget: building value exceeds its cost")
	}
	return nil
}

// validName allows letters, digits, spaces and hyphens, so a name is safe to
// put into markdown, SVG and JSON.
func validName(s string) bool {
	if len(s) == 0 || len(s) > maxNameSize || s[0] == ' ' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		letter := c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
		if !letter && !(c >= '0' && c <= '9') && c != ' ' && c != '-' {
			return false
		}
	}
	return true
}

func terrainDefense(t int) int {
	switch t {
	case Forest:
		return 25
	case Hill:
		return 50
	}
	return 0
}

func terrainIncome(t int) int {
	if t == Gold {
		return baseIncome + goldIncome
	}
	return baseIncome
}

func terrainPoints(t int) int {
	switch t {
	case Gold:
		return 2
	case Crown:
		return 10
	}
	return 1
}

// beats returns the class that class c is strong against.
func beats(c int) int { return (c + 1) % NumClasses }
