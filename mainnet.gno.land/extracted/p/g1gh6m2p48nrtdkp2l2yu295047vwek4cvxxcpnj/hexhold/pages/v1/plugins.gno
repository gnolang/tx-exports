package pages

import (
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
)

// Source names the plugin realm that added a unit type (unit true) or a
// building type, or returns "" for a built-in one.
type Source func(unit bool, id int) string

var classWords = [engine.NumClasses]string{"spear", "rider", "archer"}

// ClassWord names a unit class in one word.
func ClassWord(c int) string { return classWords[c] }

// Rules lists every unit and building type as JSON.
func Rules(rs *engine.Ruleset, source Source) string {
	var b strings.Builder
	b.WriteString(`{"units":[`)
	for id := 0; id < rs.NumUnits(); id++ {
		u, _ := rs.Unit(id)
		if id > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + strconv.Itoa(id) + `,"name":"` + u.Name + `","class":` + strconv.Itoa(u.Class) +
			`,"attack":` + strconv.Itoa(u.Attack) + `,"defense":` + strconv.Itoa(u.Defense) + `,"cost":` + strconv.Itoa(u.Cost) +
			`,"plugin":"` + source(true, id) + `"}`)
	}
	b.WriteString(`],"buildings":[`)
	for id := 1; id < rs.NumBuildings(); id++ {
		bt, _ := rs.Building(id)
		if id > 1 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + strconv.Itoa(id) + `,"name":"` + bt.Name + `","cost":` + strconv.Itoa(bt.Cost) +
			`,"defense":` + strconv.Itoa(bt.DefensePct) + `,"income":` + strconv.Itoa(bt.Income) +
			`,"barracks":` + strconv.FormatBool(bt.Barracks) + `,"plugin":"` + source(false, id) + `"}`)
	}
	b.WriteString("]}")
	return b.String()
}

// Plugins is the page that lists every type with its budget.
func Plugins(base string, rs *engine.Ruleset, source Source, perPlugin int) string {
	var b strings.Builder
	b.WriteString("# Plugins\n\n[Back to the map](" + base + ")\n\n")
	b.WriteString("Any realm can add unit and building types to this world by calling `RegisterUnit` or `RegisterBuilding`, " +
		"usually from its `init`. A plugin sends a stat block, never code: the engine checks it against a balance budget " +
		"and rejects it if it is over, and no plugin code runs while turns resolve. Each plugin may add " +
		strconv.Itoa(perPlugin) + " types.\n\n")

	b.WriteString("## Units\n\nBudget: attack + defense at most 2 × cost, each at least cost / 2. " +
		"Pick one type per class when you join with [JoinWith](" + base + "$help&func=JoinWith).\n\n")
	b.WriteString("| Id | Name | Class | Attack | Defense | Cost | Budget used | Added by |\n|---:|---|---|---:|---:|---:|---:|---|\n")
	for id := 0; id < rs.NumUnits(); id++ {
		u, _ := rs.Unit(id)
		b.WriteString("| " + strconv.Itoa(id) + " | " + u.Name + " | " + classWords[u.Class] + " | " + strconv.Itoa(u.Attack) + " | " +
			strconv.Itoa(u.Defense) + " | " + strconv.Itoa(u.Cost) + " | " + strconv.Itoa(u.Attack+u.Defense) + " of " +
			strconv.Itoa(2*u.Cost) + " | " + link(source(true, id)) + " |\n")
	}

	b.WriteString("\n## Buildings\n\nBudget: defense % + 10 × income, plus 60 for a barracks, at most the cost. " +
		"Build one with the order `B:hex:id`; in the [order helper](" + base + ":orders) add `&orders=B:hex:id` to the page address.\n\n")
	b.WriteString("| Id | Name | Cost | Defense | Income | Recruits | Budget used | Added by |\n|---:|---|---:|---:|---:|---|---:|---|\n")
	for id := engine.Farm; id < rs.NumBuildings(); id++ {
		bt, _ := rs.Building(id)
		value := bt.DefensePct + 10*bt.Income
		recruits := "no"
		if bt.Barracks {
			value += 60
			recruits = "yes"
		}
		b.WriteString("| " + strconv.Itoa(id) + " | " + bt.Name + " | " + strconv.Itoa(bt.Cost) + " | +" + strconv.Itoa(bt.DefensePct) + "% | " +
			strconv.Itoa(bt.Income) + " | " + recruits + " | " + strconv.Itoa(value) + " of " + strconv.Itoa(bt.Cost) + " | " +
			link(source(false, id)) + " |\n")
	}
	return b.String()
}

// link points at a plugin realm, named by the last two parts of its path.
func link(path string) string {
	if path == "" {
		return "built in"
	}
	parts := strings.Split(path, "/")
	name := parts[len(parts)-1]
	if len(parts) > 1 {
		name = parts[len(parts)-2] + "/" + name
	}
	return "[" + name + "](" + strings.TrimPrefix(path, "gno.land") + ")"
}
