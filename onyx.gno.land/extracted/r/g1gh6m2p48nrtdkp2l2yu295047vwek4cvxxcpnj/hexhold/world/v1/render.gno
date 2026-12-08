package world

import (
	"encoding/hex"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

const (
	webPath    = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v1"
	enginePath = "/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v1"
)

// Render shows the world in gnoweb:
//
//	""             the map, the players and the latest turns
//	turn/N         a replay of turn N, recomputed from its inputs
//	turn/N/F       fight F of turn N
//	player/N       one player
//	map            the map with every hex index
//	orders         a helper that builds a Play call
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	parts := strings.Split(route, "/")
	s := current
	switch {
	case route == "":
		return home(s)
	case parts[0] == "turn" && (len(parts) == 2 || len(parts) == 3):
		t, err := strconv.Atoi(parts[1])
		if err != nil {
			break
		}
		fight := 0
		if len(parts) == 3 {
			if fight, err = strconv.Atoi(parts[2]); err != nil {
				break
			}
		}
		return turnPage(s, t, fight)
	case parts[0] == "player" && len(parts) == 2:
		if p, err := strconv.Atoi(parts[1]); err == nil && p >= 1 && p <= len(s.seats) {
			return playerPage(s, p)
		}
	case route == "map":
		return "# Hex numbers\n\n[Back to the map](" + webPath + ")\n\nOrders name hexes by these numbers.\n\n" +
			mapImage(s.world, nil, true) + "\n"
	case route == "orders":
		return ordersPage(s, query)
	}
	return "# Not found\n\n[Back to the map](" + webPath + ")\n"
}

func home(s *season) string {
	var b strings.Builder
	b.WriteString("# Hexhold · season " + strconv.Itoa(s.number) + "\n\n")
	b.WriteString("A territory war on a shared hex map. Hidden orders, one move per epoch, every turn replayable.\n\n")
	b.WriteString(s.clock(time.Now().Unix()) + "\n\n")
	b.WriteString(mapImage(s.world, nil, false) + "\n\n")
	b.WriteString(legend() + "\n\n")

	b.WriteString("## Players\n\n")
	if len(s.seats) == 0 {
		b.WriteString("Nobody has joined yet. [Join](" + webPath + "$help&func=Join) and the map is yours.\n\n")
	} else {
		b.WriteString("| | Player | Hexes | Gold | Score | Shield |\n|---|---|---:|---:|---:|---:|\n")
		for _, p := range s.ranking() {
			pl := s.world.Player(p)
			shield := "-"
			if pl.Shield > 0 {
				shield = strconv.Itoa(pl.Shield) + " epochs"
			}
			b.WriteString("| " + swatch(p) + " | [" + s.name(p) + "](" + webPath + ":player/" + strconv.Itoa(p) + ") | " +
				strconv.Itoa(pl.Tiles) + " | " + strconv.Itoa(pl.Gold) + " | " + strconv.Itoa(pl.Score) + " | " + shield + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest turns\n\n")
	shown := 0
	for i := len(s.log) - 1; i >= 0 && shown < 10; i-- {
		e := s.log[i]
		if e.kind != turned {
			continue
		}
		shown++
		line := "- [Turn " + strconv.Itoa(e.turn) + "](" + webPath + ":turn/" + strconv.Itoa(e.turn) + "): "
		if e.hash == "" {
			line += "being resolved"
		} else {
			line += plural(strings.Count(e.orders, "\n"), "player", "players") + " moved, " +
				plural(e.fights, "fight", "fights") + ", " + plural(e.captures, "capture", "captures")
		}
		b.WriteString(line + "\n")
	}
	if shown == 0 {
		b.WriteString("No turn has been resolved yet.\n")
	}

	b.WriteString("\n## How to play\n\n")
	b.WriteString("1. [Join](" + webPath + "$help&func=Join). You get a keep and the hexes around it. A new keep cannot be attacked for " +
		strconv.Itoa(mapConfig.Shield) + " epochs, unless you attack another player first.\n")
	b.WriteString("2. Write up to 8 orders, such as `R:12:0:5;M:12:13:5:0:0`: recruit 5 spearmen at hex 12, then march them to hex 13. The [rules](" + enginePath + ") list every order.\n")
	b.WriteString("3. Seal them: the [order helper](" + webPath + ":orders) turns orders and a secret salt into a commitment and a ready [Play](" + webPath + "$help&func=Play) call.\n")
	b.WriteString("4. In the next epoch, Play again: reveal last turn's orders and seal the next ones in the same call. Sealed orders that are never revealed cost 25% of your gold.\n")
	b.WriteString("5. Once its reveal epoch is over, anyone can resolve a turn with [Crank](" + webPath + "$help&func=Crank). Each turn gets a replay page.\n\n")
	b.WriteString("Only pending orders are secret. The map, the armies and the gold of every player are public chain state.\n")

	if len(past) > 0 {
		b.WriteString("\n## Past seasons\n\n")
		for i := len(past) - 1; i >= 0; i-- {
			r := past[i]
			line := "- Season " + strconv.Itoa(r.number) + ": " + plural(r.turns, "turn", "turns") + ", " + plural(r.players, "player", "players")
			if r.winner != "" {
				line += ", won by `" + short(r.winner) + "` with " + strconv.Itoa(r.score) + " points"
			}
			b.WriteString(line + ". Final hash `" + r.hash[:16] + "`\n")
		}
	}
	return b.String()
}

// clock says which turns take orders and reveals at unix time now.
func (s *season) clock(now int64) string {
	open := s.epochAt(now)
	if open == 0 {
		return "The season opens in " + duration(s.start-now) + "."
	}
	out := ""
	if open <= s.turns {
		left := s.start + int64(open)*s.length - now
		out = "**Turn " + strconv.Itoa(open) + "** takes orders for " + duration(left) + " more"
		if open > 1 {
			out += ", and turn " + strconv.Itoa(open-1) + " takes reveals"
		}
		out += ". "
	} else if open == s.turns+1 {
		out = "The season takes no more orders; turn " + strconv.Itoa(s.turns) + " takes reveals. "
	} else if !s.over() {
		out = "The season takes no more orders. "
	}
	switch {
	case s.over():
		out += "All " + strconv.Itoa(s.turns) + " turns are resolved; the next season starts with the next crank."
	case s.pending != nil:
		out += "Turn " + strconv.Itoa(s.resolved+1) + " is being resolved."
	case s.due(s.resolved + 1):
		out += "Turn " + strconv.Itoa(s.resolved+1) + " is ready: anyone can [crank](" + webPath + "$help&func=Crank&limit=64) it."
	case s.resolved > 0:
		out += "Turn " + strconv.Itoa(s.resolved) + " is the latest result."
	}
	return out
}

// ranking lists the players by score, best first.
func (s *season) ranking() []int {
	order := make([]int, len(s.seats))
	scores := make([]int, len(s.seats)+1)
	for p := 1; p <= len(s.seats); p++ {
		order[p-1] = p
		scores[p] = s.world.Player(p).Score
	}
	for i := 1; i < len(order); i++ {
		for j := i; j > 0 && scores[order[j]] > scores[order[j-1]]; j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	return order
}

func turnPage(s *season, t, fight int) string {
	i := s.find(t)
	if i < 0 {
		return "# Turn " + strconv.Itoa(t) + "\n\nThis turn has not been resolved yet.\n\n[Back to the map](" + webPath + ")\n"
	}
	e := s.log[i]
	if e.hash == "" {
		return "# Turn " + strconv.Itoa(t) + "\n\nThis turn is being resolved. Check again in a few seconds.\n"
	}
	before, after, events, err := s.replay(i)
	if err != nil {
		return "# Turn " + strconv.Itoa(t) + "\n\nThe replay failed: " + err.Error() + "\n"
	}
	if fight > 0 {
		return fightPage(s, t, fight, before, events)
	}

	var b strings.Builder
	turnLink := webPath + ":turn/"
	b.WriteString("# Turn " + strconv.Itoa(t) + " · season " + strconv.Itoa(s.number) + "\n\n")
	nav := "[Map](" + webPath + ")"
	if s.find(t-1) >= 0 {
		nav = "[← Turn " + strconv.Itoa(t-1) + "](" + turnLink + strconv.Itoa(t-1) + ") · " + nav
	}
	if s.find(t+1) >= 0 {
		nav += " · [Turn " + strconv.Itoa(t+1) + " →](" + turnLink + strconv.Itoa(t+1) + ")"
	}
	b.WriteString(nav + "\n\n")

	verdict := "**matches** the hash recorded when it was resolved"
	if after.Hash() != e.hash {
		verdict = "**does not match** the recorded hash `" + e.hash + "`"
	}
	b.WriteString("This page replays the turn from its stored inputs. The result, world hash `" + after.Hash()[:16] + "`, " + verdict + ".\n\n")

	b.WriteString("## Orders\n\n")
	input := e.input()
	if len(input.Orders) == 0 {
		b.WriteString("Nobody gave orders.\n\n")
	} else {
		b.WriteString("| Player | Orders |\n|---|---|\n")
		for _, po := range input.Orders {
			b.WriteString("| " + s.name(po.Player) + " | `" + engine.FormatOrders(po.Orders) + "` |\n")
		}
		b.WriteString("\n")
	}
	if len(input.Forfeits) > 0 {
		names := make([]string, len(input.Forfeits))
		for k, p := range input.Forfeits {
			names[k] = s.name(p)
		}
		b.WriteString("Sealed orders but never revealed them: " + strings.Join(names, ", ") + ".\n\n")
	}
	b.WriteString("Seed `" + hex.EncodeToString(input.Seed)[:16] + "`\n\n")

	b.WriteString("## What happened\n\n")
	if len(events) == 0 {
		b.WriteString("Nothing.\n\n")
	}
	fights := 0
	for k, ev := range events {
		line := describe(s, ev)
		if ev.Kind == engine.EvBattle || ev.Kind == engine.EvClash {
			fights++
			line += " [Fight " + strconv.Itoa(fights) + "](" + turnLink + strconv.Itoa(t) + "/" + strconv.Itoa(fights) + ")"
		}
		b.WriteString(strconv.Itoa(k+1) + ". " + line + "\n")
	}

	b.WriteString("\n## Changed hexes\n\n")
	changed := make([]bool, after.NumTiles())
	rows := ""
	for h := 0; h < after.NumTiles(); h++ {
		was, now := before.Tile(h), after.Tile(h)
		if was == now {
			continue
		}
		changed[h] = true
		rows += "| " + strconv.Itoa(h) + " | " + s.owner(was.Owner) + arrow(s.owner(was.Owner), s.owner(now.Owner)) +
			" | " + units(was.Units) + arrow(units(was.Units), units(now.Units)) +
			" | " + building(after, was.Building) + arrow(building(after, was.Building), building(after, now.Building)) + " |\n"
	}
	if rows == "" {
		b.WriteString("None.\n\n")
	} else {
		b.WriteString("| Hex | Owner | Units | Building |\n|---:|---|---|---|\n" + rows + "\n")
	}
	b.WriteString("## The map after the turn\n\nChanged hexes have a red border.\n\n" + mapImage(after, changed, false) + "\n")
	return b.String()
}

func fightPage(s *season, t, fight int, before *engine.World, events []engine.Event) string {
	n := 0
	for _, ev := range events {
		if ev.Kind != engine.EvBattle && ev.Kind != engine.EvClash {
			continue
		}
		if n++; n != fight {
			continue
		}
		var b strings.Builder
		b.WriteString("# Fight " + strconv.Itoa(fight) + " of turn " + strconv.Itoa(t) + "\n\n")
		b.WriteString("[Back to turn " + strconv.Itoa(t) + "](" + webPath + ":turn/" + strconv.Itoa(t) + ")\n\n")
		b.WriteString(describe(s, ev) + "\n\n")
		if ev.Kind == engine.EvBattle {
			tile := before.Tile(ev.Tile)
			b.WriteString("Terrain: " + terrainName(tile.Terrain) + ". Building: " + building(before, tile.Building) + ".\n\n")
		}
		b.WriteString("| Side | Role | Before | After | Strength | Luck |\n|---|---|---|---|---:|---:|\n")
		for _, side := range ev.Sides {
			role := "attacks"
			if side.Defending {
				role = "defends"
			}
			b.WriteString("| " + s.owner(side.Player) + " | " + role + " | " + units(side.Before) + " | " + units(side.After) +
				" | " + strconv.Itoa(side.Power/100) + "." + pad2(side.Power%100) + " | " + strconv.Itoa(side.Luck) + "% |\n")
		}
		b.WriteString("\nStrength is attack, or defense for the defenders, times terrain, building, counter bonus and luck. " +
			"The strongest side wins and loses as much strength as the second strongest had.\n")
		return b.String()
	}
	return "# Fight " + strconv.Itoa(fight) + " of turn " + strconv.Itoa(t) + "\n\nThere is no such fight.\n"
}

func playerPage(s *season, p int) string {
	pl := s.world.Player(p)
	var b strings.Builder
	b.WriteString("# " + s.name(p) + "\n\n[Back to the map](" + webPath + ")\n\n")
	b.WriteString("Address `" + s.seats[p-1].String() + "`\n\n")
	b.WriteString("| Hexes | Gold | Income | Upkeep | Score | Points per epoch | Shield |\n|---:|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(pl.Tiles) + " | " + strconv.Itoa(pl.Gold) + " | " + strconv.Itoa(pl.Income) + " | " +
		strconv.Itoa(pl.Upkeep) + " | " + strconv.Itoa(pl.Score) + " | " + strconv.Itoa(pl.Points) + " | " + strconv.Itoa(pl.Shield) + " |\n\n")
	if pl.Tiles == 0 {
		b.WriteString("This player has no land left and can [join](" + webPath + "$help&func=Join) again to start over.\n")
		return b.String()
	}
	b.WriteString("## Hexes\n\n| Hex | Terrain | Building | Units | Neighbours |\n|---:|---|---|---|---|\n")
	w := s.world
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
		b.WriteString("| " + strconv.Itoa(h) + " | " + terrainName(tile.Terrain) + " | " + building(w, tile.Building) + " | " +
			units(tile.Units) + " | " + strings.Join(near, " ") + " |\n")
	}
	return b.String()
}

// ordersPage seals orders for a Play call. The page is computed by the node
// behind gnoweb, which therefore sees the orders; the web client seals them in
// the browser instead.
func ordersPage(s *season, query string) string {
	q, _ := url.ParseQuery(query)
	var b strings.Builder
	b.WriteString("# Order helper\n\n[Back to the map](" + webPath + ")\n\n")
	b.WriteString("Fill in your player number, the orders for the turn that is open now, and a secret salt you will remember " +
		"(8 to 64 letters or digits). To reveal last turn's orders in the same call, add them and their salt too.\n\n")
	b.WriteString("The gnoweb server computes this page, so it sees what you type here. Nobody else does until you reveal.\n\n")
	open := s.epoch()
	p, err := strconv.Atoi(q.Get("player"))
	if err != nil || p < 1 || p > len(s.seats) {
		p = 0
	}
	known := ""
	if p > 0 {
		known = strconv.Itoa(p)
	}
	b.WriteString("<gno-form path=\"orders\">\n")
	b.WriteString("  <gno-input name=\"player\" type=\"number\" placeholder=\"your player number\" value=\"" + known + "\" />\n")
	b.WriteString("  <gno-input name=\"orders\" placeholder=\"orders for turn " + strconv.Itoa(open) + "\" />\n")
	b.WriteString("  <gno-input name=\"salt\" placeholder=\"secret salt\" />\n")
	b.WriteString("  <gno-input name=\"last\" placeholder=\"last turn's orders, to reveal\" />\n")
	b.WriteString("  <gno-input name=\"lastsalt\" placeholder=\"last turn's salt\" />\n")
	b.WriteString("</gno-form>\n\n")
	if query == "" {
		return b.String()
	}

	if p == 0 {
		return b.String() + "**That is not a player number.**\n"
	}
	commitment := ""
	if orders, salt := q.Get("orders"), q.Get("salt"); orders != "" || salt != "" {
		if problem := check(orders, salt); problem != "" {
			return b.String() + "**" + problem + "**\n"
		}
		commitment = Commitment(open, p, orders, salt)
	}
	last, lastSalt := q.Get("last"), q.Get("lastsalt")
	if last != "" || lastSalt != "" {
		if problem := check(last, lastSalt); problem != "" {
			return b.String() + "**Last turn: " + strings.ToLower(problem[:1]) + problem[1:] + "**\n"
		}
	}
	b.WriteString("## Your Play call for turn " + strconv.Itoa(open) + "\n\n")
	if commitment != "" {
		b.WriteString("Commitment: `" + commitment + "`\n\n")
	}
	b.WriteString("Send it before turn " + strconv.Itoa(open) + " closes; keep your orders and salt for the reveal.\n\n")
	b.WriteString("<gno-form exec=\"Play\">\n")
	field := func(name, value, label string) {
		b.WriteString("  <gno-input name=\"" + name + "\" value=\"" + value + "\" placeholder=\"" + label + "\" description=\"" + label + "\" readonly=\"true\" />\n")
	}
	field("turn", strconv.Itoa(open), "turn")
	field("commitment", commitment, "commitment for this turn")
	field("orders", last, "last turn's orders, revealed")
	field("salt", lastSalt, "last turn's salt, revealed")
	b.WriteString("</gno-form>\n")
	return b.String()
}

// check returns what is wrong with orders and a salt typed into the helper.
func check(orders, salt string) string {
	if _, err := engine.ParseOrders(orders); err != nil {
		return "These orders cannot be read. Write them exactly as the rules show, at most 8, separated by \";\"."
	}
	if len(salt) < 8 || len(salt) > 64 {
		return "The salt must be 8 to 64 characters."
	}
	for _, c := range salt {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9') {
			return "The salt can only have letters and digits."
		}
	}
	return ""
}

func describe(s *season, ev engine.Event) string {
	who := s.name(ev.Player)
	at := "hex " + strconv.Itoa(ev.Tile)
	switch ev.Kind {
	case engine.EvForfeit:
		return who + " did not reveal and lost " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvShieldEnded:
		return who + " attacked another player and gave up the newcomer shield."
	case engine.EvRejected:
		return who + "'s order " + strconv.Itoa(ev.Order+1) + " was skipped: " + ev.Reason + "."
	case engine.EvRecruited:
		return who + " recruited " + units(ev.Units) + " at " + at + " for " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvBuilt:
		b, _ := rules.Building(ev.Building)
		return who + " built a " + b.Name + " at " + at + " for " + strconv.Itoa(ev.Gold) + " gold."
	case engine.EvDeparted:
		return who + " sent " + units(ev.Units) + " from hex " + strconv.Itoa(ev.From) + " to " + at + "."
	case engine.EvClash:
		return "Armies met on the way between hex " + strconv.Itoa(ev.From) + " and " + at + "."
	case engine.EvReinforced:
		return units(ev.Units) + " of " + who + " arrived at " + at + "."
	case engine.EvBattle:
		return "Battle for " + at + "."
	case engine.EvCaptured:
		return who + " took " + at + " from " + s.owner(ev.Prev) + "."
	}
	return "Event " + strconv.Itoa(ev.Kind) + "."
}

func (s *season) name(p int) string { return "Player " + strconv.Itoa(p) }

func (s *season) owner(p int) string {
	if p == 0 {
		return "neutral"
	}
	return s.name(p)
}

func short(a address) string {
	str := a.String()
	if len(str) < 14 {
		return str
	}
	return str[:8] + "…" + str[len(str)-4:]
}

func units(u engine.Units) string {
	names := [engine.NumClasses]string{"spearmen", "riders", "archers"}
	var parts []string
	for c, n := range u {
		if n > 0 {
			parts = append(parts, strconv.Itoa(n)+" "+names[c])
		}
	}
	if len(parts) == 0 {
		return "nobody"
	}
	return strings.Join(parts, ", ")
}

func building(w *engine.World, id int) string {
	if id == engine.NoBuilding {
		return "-"
	}
	b, _ := w.Rules().Building(id)
	return b.Name
}

func terrainName(t int) string { return terrainNames[t] }

func arrow(was, now string) string {
	if was == now {
		return ""
	}
	return " → " + now
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func pad2(n int) string {
	if n < 10 {
		return "0" + strconv.Itoa(n)
	}
	return strconv.Itoa(n)
}

func duration(seconds int64) string {
	if seconds < 60 {
		return strconv.FormatInt(seconds, 10) + " s"
	}
	if seconds < 3600 {
		return strconv.FormatInt(seconds/60, 10) + " min"
	}
	return strconv.FormatInt(seconds/3600, 10) + " h " + strconv.FormatInt(seconds%3600/60, 10) + " min"
}
