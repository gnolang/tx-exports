package world

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
)

// Plugins add unit and building types to the world. A plugin is a realm that
// calls RegisterUnit or RegisterBuilding, usually from its init. It hands over
// data only, a stat block, which the engine checks against its balance budget
// and rejects when it is over. No plugin code runs while turns resolve. A type
// keeps its id for good, so every old replay still recomputes.

// pluginTypes is how many types one plugin may add.
const pluginTypes = 4

// addition records which plugin added a type.
type addition struct {
	plugin string
	unit   bool
	id     int
}

var additions []addition

// RegisterUnit adds a unit type and returns its id. Players pick it with
// JoinWith. The budget: attack + defense at most 2 x cost, each at least
// cost / 2, cost 8 to 40.
func RegisterUnit(cur realm, name string, class, attack, defense, cost int) int {
	path := plugin(cur, name)
	id, err := rules.AddUnit(engine.UnitType{Name: name, Class: class, Attack: attack, Defense: defense, Cost: cost})
	if err != nil {
		panic(err.Error())
	}
	additions = append(additions, addition{plugin: path, unit: true, id: id})
	chain.Emit("UnitAdded", "plugin", path, "id", strconv.Itoa(id), "name", name)
	return id
}

// RegisterBuilding adds a building type and returns its id. Players build it
// with an order "B:hex:id". The budget: defense percent + 10 x income, plus 60
// for a barracks, at most the cost; cost 40 to 300.
func RegisterBuilding(cur realm, name string, cost, defensePct, income int, barracks bool) int {
	path := plugin(cur, name)
	id, err := rules.AddBuilding(engine.BuildingType{Name: name, Cost: cost, DefensePct: defensePct, Income: income, Barracks: barracks})
	if err != nil {
		panic(err.Error())
	}
	additions = append(additions, addition{plugin: path, id: id})
	chain.Emit("BuildingAdded", "plugin", path, "id", strconv.Itoa(id), "name", name)
	return id
}

// plugin checks that the caller is a realm with room for one more type, and
// that the name is new.
func plugin(cur realm, name string) string {
	caller := cur.Previous()
	if caller.IsUser() {
		panic("only a realm can add types: deploy a plugin realm that calls this from its init")
	}
	path := caller.PkgPath()
	n := 0
	for _, a := range additions {
		if a.plugin == path {
			n++
		}
	}
	if n >= pluginTypes {
		panic("a plugin may add at most " + strconv.Itoa(pluginTypes) + " types")
	}
	for id := 0; id < rules.NumUnits(); id++ {
		if u, _ := rules.Unit(id); strings.EqualFold(u.Name, name) {
			panic("a unit type is already called " + name)
		}
	}
	for id := 0; id < rules.NumBuildings(); id++ {
		if b, _ := rules.Building(id); strings.EqualFold(b.Name, name) {
			panic("a building type is already called " + name)
		}
	}
	return path
}

func addedBy(unit bool, id int) string {
	for _, a := range additions {
		if a.unit == unit && a.id == id {
			return a.plugin
		}
	}
	return ""
}

// Rules lists every unit and building type as JSON, built-in and added.
func Rules() string { return pages.Rules(rules, addedBy) }
