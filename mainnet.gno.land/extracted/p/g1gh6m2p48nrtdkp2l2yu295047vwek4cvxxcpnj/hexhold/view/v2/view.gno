// Package view turns Hexhold worlds, events and orders into markdown for
// gnoweb: an SVG map, event lines, fight tables and an order form. Realms
// that host a game share it, so every game reads the same way.
package view

import (
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
)

// Names gives a player's name; player 0 is never asked for.
type Names func(p int) string

// ownerName is a plain function, not a method on Names: mainnet does not
// enable methods declared on a func type in /p/ packages.
func ownerName(name Names, p int) string {
	if p == 0 {
		return "neutral"
	}
	return name(p)
}

// Event describes one event in a sentence.
func Event(w *engine.World, ev engine.Event, name Names) string {
	who := ownerName(name, ev.Player)
	at := "hex " + strconv.Itoa(ev.Tile)
	switch ev.Kind {
	case engine.EvForfeit:
		return who + " did not reveal and lost " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvShieldEnded:
		return who + " attacked another player and gave up the newcomer shield."
	case engine.EvRejected:
		return who + "'s order " + strconv.Itoa(ev.Order+1) + " was skipped: " + ev.Reason + "."
	case engine.EvRecruited:
		return who + " recruited " + Units(ev.Units) + " at " + at + " for " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvBuilt:
		return who + " built a " + Building(w, ev.Building) + " at " + at + " for " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvDeparted:
		return who + " sent " + Units(ev.Units) + " from hex " + strconv.Itoa(ev.From) + " to " + at + "."
	case engine.EvClash:
		return "Armies met on the way between hex " + strconv.Itoa(ev.From) + " and " + at + "."
	case engine.EvReinforced:
		return Units(ev.Units) + " of " + who + " arrived at " + at + "."
	case engine.EvBattle:
		return "Battle for " + at + "."
	case engine.EvCaptured:
		return who + " took " + at + " from " + ownerName(name, ev.Prev) + "."
	}
	return "Event " + strconv.Itoa(ev.Kind) + "."
}

// IsFight reports whether an event is a battle or a clash.
func IsFight(ev engine.Event) bool { return ev.Kind == engine.EvBattle || ev.Kind == engine.EvClash }

// FightNote explains the strength column of a fight table.
const FightNote = "Strength is attack, or defense for the defenders, times terrain, building, counter bonus and luck. " +
	"The strongest side wins and loses as much strength as the second strongest had."

// Fight explains a battle or clash: where it was and every side's strength.
// before is the world before the turn. Show FightNote once near it.
func Fight(before *engine.World, ev engine.Event, name Names) string {
	var b strings.Builder
	b.WriteString(Event(before, ev, name) + "\n\n")
	if ev.Kind == engine.EvBattle {
		tile := before.Tile(ev.Tile)
		b.WriteString("Terrain: " + Terrain(tile.Terrain) + ". Building: " + Building(before, tile.Building) + ".\n\n")
	}
	b.WriteString("| Side | Before | After | Strength | Luck |\n|---|---|---|---:|---:|\n")
	for _, side := range ev.Sides {
		role := " (attacks)"
		if side.Defending {
			role = " (defends)"
		}
		b.WriteString("| " + ownerName(name, side.Player) + role + " | " + Units(side.Before) + " | " + Units(side.After) +
			" | " + strconv.Itoa((side.Power+50)/100) + " | " + strconv.Itoa(side.Luck) + "% |\n")
	}
	return b.String()
}

// Changes lists the hexes that differ between two states of a world as a
// markdown table, and marks them for Map. The table is "" if nothing changed.
func Changes(before, after *engine.World, name Names) (string, []bool) {
	changed := make([]bool, after.NumTiles())
	rows := ""
	for h := 0; h < after.NumTiles(); h++ {
		was, now := before.Tile(h), after.Tile(h)
		if was == now {
			continue
		}
		changed[h] = true
		rows += "| " + strconv.Itoa(h) + " | " + ownerName(name, was.Owner) + arrow(ownerName(name, was.Owner), ownerName(name, now.Owner)) +
			" | " + Units(was.Units) + arrow(Units(was.Units), Units(now.Units)) +
			" | " + Building(after, was.Building) + arrow(Building(after, was.Building), Building(after, now.Building)) + " |\n"
	}
	if rows == "" {
		return "", changed
	}
	return "| Hex | Owner | Units | Building |\n|---:|---|---|---|\n" + rows, changed
}

// Order says what an order does, in words.
func Order(w *engine.World, o engine.Order) string {
	switch o.Kind {
	case engine.OrderRecruit:
		var u engine.Units
		u[o.Class] = o.Count
		return "Recruit " + Units(u) + " at hex " + strconv.Itoa(o.Tile) + "."
	case engine.OrderBuild:
		return "Build a " + Building(w, o.Building) + " at hex " + strconv.Itoa(o.Tile) + "."
	}
	return "March " + Units(o.Units) + " from hex " + strconv.Itoa(o.Tile) + " to hex " + strconv.Itoa(o.To) + "."
}

// Units counts units in words, such as "5 spearmen, 2 archers".
func Units(u engine.Units) string {
	var parts []string
	for c, n := range u {
		if n > 0 {
			parts = append(parts, strconv.Itoa(n)+" "+classNames[c])
		}
	}
	if len(parts) == 0 {
		return "nobody"
	}
	return strings.Join(parts, ", ")
}

// Building names a building type, or "-" for none.
func Building(w *engine.World, id int) string {
	if id == engine.NoBuilding {
		return "-"
	}
	b, _ := w.Rules().Building(id)
	return b.Name
}

// Terrain names a terrain kind.
func Terrain(t int) string { return terrainNames[t] }

// Plural writes a count with the right noun.
func Plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func arrow(was, now string) string {
	if was == now {
		return ""
	}
	return " → " + now
}

// EventJSON writes an event as a JSON object, for clients.
func EventJSON(ev engine.Event) string {
	out := `{"kind":` + strconv.Itoa(ev.Kind) + `,"player":` + strconv.Itoa(ev.Player) + `,"prev":` + strconv.Itoa(ev.Prev) +
		`,"tile":` + strconv.Itoa(ev.Tile) + `,"from":` + strconv.Itoa(ev.From) + `,"units":[` + Ints(ev.Units[:]) +
		`],"building":` + strconv.Itoa(ev.Building) + `,"gold":` + strconv.Itoa(ev.Gold) + `,"order":` + strconv.Itoa(ev.Order)
	if ev.Reason != "" {
		out += `,"reason":` + strconv.Quote(ev.Reason)
	}
	if len(ev.Sides) > 0 {
		out += `,"sides":[`
		for k, side := range ev.Sides {
			if k > 0 {
				out += ","
			}
			out += `{"player":` + strconv.Itoa(side.Player) + `,"defending":` + strconv.FormatBool(side.Defending) +
				`,"before":[` + Ints(side.Before[:]) + `],"after":[` + Ints(side.After[:]) +
				`],"power":` + strconv.Itoa(side.Power) + `,"luck":` + strconv.Itoa(side.Luck) + `}`
		}
		out += "]"
	}
	return out + "}"
}

// Ints joins numbers with commas, for JSON arrays.
func Ints(v []int) string {
	parts := make([]string, len(v))
	for i, n := range v {
		parts[i] = strconv.Itoa(n)
	}
	return strings.Join(parts, ",")
}
