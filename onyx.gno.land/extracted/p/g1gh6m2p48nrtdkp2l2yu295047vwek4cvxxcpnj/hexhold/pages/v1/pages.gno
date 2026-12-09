// Package pages builds the longer gnoweb pages of the Hexhold season world:
// replays, the order helper, plugins, badges and past seasons. It holds no
// state. Keeping the page text here, outside the realm, keeps the realm small
// enough to deploy on a testnet that caps package approval gas.
//
// Every function takes base, the gnoweb path of the realm, for its links.
package pages

import (
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// Ranking lists the players best first: by score, then hexes, then the
// lower number, the order engine.Leader uses.
func Ranking(w *engine.World) []int {
	ahead := func(p, q int) bool {
		a, b := w.Player(p), w.Player(q)
		return a.Score > b.Score || a.Score == b.Score && a.Tiles > b.Tiles
	}
	var ranks []int
	for p := 1; p <= w.NumPlayers(); p++ {
		i := len(ranks)
		ranks = append(ranks, p)
		for ; i > 0 && ahead(p, ranks[i-1]); i-- {
			ranks[i] = ranks[i-1]
		}
		ranks[i] = p
	}
	return ranks
}

// Duration says how long a number of seconds is: "45 s", "12 min", "4 h 5 min".
func Duration(seconds int64) string {
	if seconds < 60 {
		return strconv.FormatInt(seconds, 10) + " s"
	}
	if seconds < 3600 {
		return strconv.FormatInt(seconds/60, 10) + " min"
	}
	h := strconv.FormatInt(seconds/3600, 10) + " h"
	if m := seconds % 3600 / 60; m > 0 {
		h += " " + strconv.FormatInt(m, 10) + " min"
	}
	return h
}

// Short abbreviates an address for tables.
func Short(a address) string {
	str := a.String()
	if len(str) < 14 {
		return str
	}
	return str[:8] + "…" + str[len(str)-4:]
}

// Ordinal writes 1 as "1st", 2 as "2nd" and so on.
func Ordinal(n int) string {
	suffix := "th"
	switch {
	case n%100 >= 11 && n%100 <= 13:
	case n%10 == 1:
		suffix = "st"
	case n%10 == 2:
		suffix = "nd"
	case n%10 == 3:
		suffix = "rd"
	}
	return strconv.Itoa(n) + suffix
}

// HowToPlay is the rules summary at the foot of the map page.
func HowToPlay(base string, shield int) string {
	return "## How to play\n\n" +
		"1. [Join](" + base + "$help&func=Join). You get a keep and the hexes around it. A new keep cannot be attacked for " +
		strconv.Itoa(shield) + " epochs, unless you attack another player first.\n" +
		"2. Open the [order helper](" + base + ":orders). Pick up to " + strconv.Itoa(engine.MaxOrders) + " orders: recruit at your keep, " +
		"build, march to a neighbouring hex. The [hex numbers](" + base + ":map) and your player page show where things are.\n" +
		"3. Add a secret salt. The helper seals your orders into a commitment and fills in a [Play](" + base + "$help&func=Play) call. Send it.\n" +
		"4. In the next epoch, Play again: reveal last turn's orders and seal the next ones in the same call. " +
		"Sealed orders that are never revealed cost " + strconv.Itoa(engine.ForfeitPercent) + "% of your gold.\n" +
		"5. Once its reveal epoch is over, anyone can resolve a turn with [Crank](" + base + "$help&func=Crank). Each turn gets a replay page.\n\n" +
		"Only pending orders are secret. The map, the armies and the gold of every player are public chain state.\n"
}

// Hexes is the table of player p's hexes and their neighbours.
func Hexes(w *engine.World, p int) string {
	var b strings.Builder
	b.WriteString("## Hexes\n\n| Hex | Terrain | Building | Units | Neighbours |\n|---:|---|---|---|---|\n")
	for h := 0; h < w.NumTiles(); h++ {
		tile := w.Tile(h)
		if tile.Owner != p {
			continue
		}
		var near []string
		for d := 0; d < engine.NumDirs; d++ {
			if n := w.Neighbor(h, d); n >= 0 && w.Tile(n).Terrain != engine.Mountain {
				near = append(near, strconv.Itoa(n))
			}
		}
		b.WriteString("| " + strconv.Itoa(h) + " | " + view.Terrain(tile.Terrain) + " | " + view.Building(w, tile.Building) + " | " +
			view.Units(tile.Units) + " | " + strings.Join(near, " ") + " |\n")
	}
	return b.String()
}

// Turn is the part of a turn's replay page after its orders: what happened,
// the changed hexes and the map after the turn.
func Turn(base string, t int, before, after *engine.World, events []engine.Event, names view.Names) string {
	var b strings.Builder
	b.WriteString("## What happened\n\n")
	if len(events) == 0 {
		b.WriteString("Nothing.\n\n")
	}
	fights := 0
	for k, ev := range events {
		line := view.Event(after, ev, names)
		if view.IsFight(ev) {
			fights++
			line += " [Fight " + strconv.Itoa(fights) + "](" + base + ":turn/" + strconv.Itoa(t) + "/" + strconv.Itoa(fights) + ")"
		}
		b.WriteString(strconv.Itoa(k+1) + ". " + line + "\n")
	}
	b.WriteString("\n## Changed hexes\n\n")
	table, changed := view.Changes(before, after, names)
	if table == "" {
		table = "None.\n"
	}
	b.WriteString(table + "\n## The map after the turn\n\nChanged hexes have a red border.\n\n" + view.Map(after, changed, false) + "\n")
	return b.String()
}

// Fight is the page of the fight-th fight of turn t.
func Fight(base string, t, fight int, before *engine.World, events []engine.Event, names view.Names) string {
	title := "# Fight " + strconv.Itoa(fight) + " of turn " + strconv.Itoa(t) + "\n\n"
	n := 0
	for _, ev := range events {
		if view.IsFight(ev) {
			if n++; n == fight {
				return title + "[Back to turn " + strconv.Itoa(t) + "](" + base + ":turn/" + strconv.Itoa(t) + ")\n\n" +
					view.Fight(before, ev, names) + "\n" + view.FightNote + "\n"
			}
		}
	}
	return title + "There is no such fight.\n"
}
