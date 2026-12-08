package arena

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

const (
	webPath   = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/arena/v1"
	worldPath = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v2"
)

// Render shows the arena in gnoweb:
//
//	""                    how to play, today's best and the latest battles
//	play/SEED             a new battle on the map of SEED
//	play/SEED/MOVES       the battle after the person's MOVES (see joinMoves)
//	game/N                recorded battle N, as it ended
//	game/N/T              turn T of recorded battle N
//
// A play page takes the next turn's orders from its form (query), and also
// understands ?suggest=1 (fill in a bot's suggestion), ?auto=1 (a bot plays
// the rest of the battle) and ?numbers=1 (show hex numbers on the map).
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	q, _ := url.ParseQuery(query)
	parts := strings.SplitN(route, "/", 3)
	switch {
	case route == "":
		return home(time.Now().Unix())
	case parts[0] == "play" && len(parts) >= 2:
		moves := ""
		if len(parts) == 3 {
			moves = parts[2]
		}
		return playPage(parts[1], moves, q)
	case parts[0] == "game" && len(parts) >= 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 1 || id > len(records) {
			break
		}
		r := records[id-1]
		moves := splitMoves(r.moves)
		if len(parts) == 3 {
			t, err := strconv.Atoi(parts[2])
			if err != nil || t < 1 || t > len(moves) {
				break
			}
			moves = moves[:t]
		}
		g, err := replay(r.seed, moves)
		if err != nil {
			return "# Battle " + parts[1] + "\n\nThe replay failed: " + err.Error() + "\n"
		}
		return battle(g, &r, q, "")
	}
	return "# Not found\n\n[Arena](" + webPath + ")\n"
}

func home(now int64) string {
	today := daily(now)
	fresh := "m" + strconv.FormatInt(now, 36)
	var b strings.Builder
	b.WriteString("# Hexhold arena\n\n")
	b.WriteString("Quick mode: you against three house bots on a small hex map, " + strconv.Itoa(turns) + " turns. " +
		"No waiting and no wallet: each turn is worked out on the spot from your orders, by the same engine that runs the " +
		"[season world](" + worldPath + "). When you finish, one transaction makes your battle an official replay.\n\n")
	b.WriteString("**[Play today's battle](" + webPath + ":play/" + today + ")** · [A fresh map](" + webPath + ":play/" + fresh + ") · " +
		"[Watch a bot play a whole battle](" + webPath + ":play/" + fresh + "?auto=1)\n\n")
	b.WriteString("## How to play\n\n")
	b.WriteString("- You hold the keep (K) in your colour and the hexes around it. Each turn, give up to " + strconv.Itoa(engine.MaxOrders) +
		" orders: recruit at your keep, build, and march to neighbouring hexes. The bots order at the same time.\n")
	b.WriteString("- Spearmen beat riders, riders beat archers, archers beat spearmen. Hills, forests, towers and keeps help defenders.\n")
	b.WriteString("- Every hex you hold scores each turn; gold hexes and the crown in the middle score more. Most points after " +
		strconv.Itoa(turns) + " turns wins.\n")
	b.WriteString("- Stuck? Each turn has a link that fills in what a bot would do in your place.\n\n")

	b.WriteString("## Today's best\n\nEveryone gets the same map today (seed `" + today + "`), so these scores compare.\n\n")
	var best []record
	for _, r := range records {
		if r.seed == today {
			best = append(best, r)
		}
	}
	for i := 1; i < len(best); i++ {
		for j := i; j > 0 && best[j].score > best[j-1].score; j-- {
			best[j], best[j-1] = best[j-1], best[j]
		}
	}
	if len(best) == 0 {
		b.WriteString("Nobody has recorded today's battle yet.\n\n")
	} else {
		b.WriteString("| | Player | Score | Place | Battle |\n|---:|---|---:|---|---|\n")
		for i, r := range best {
			if i == 10 {
				break
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + short(r.player) + "` | " + strconv.Itoa(r.score) + " | " + place(r.rank) +
				" | [#" + strconv.Itoa(r.id) + "](" + webPath + ":game/" + strconv.Itoa(r.id) + ") |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest battles\n\n")
	if len(records) == 0 {
		b.WriteString("None yet.\n")
	}
	for i := len(records) - 1; i >= 0 && i >= len(records)-10; i-- {
		r := records[i]
		b.WriteString("- [Battle #" + strconv.Itoa(r.id) + "](" + webPath + ":game/" + strconv.Itoa(r.id) + "): `" + short(r.player) +
			"` finished " + place(r.rank) + " with " + strconv.Itoa(r.score) + " points on `" + r.seed + "`\n")
	}
	return b.String()
}

// playPage rebuilds a battle and plays the turn its query asks for.
func playPage(seed, moves string, q url.Values) string {
	g, err := replay(seed, splitMoves(moves))
	if err != nil {
		return "# Arena\n\n**" + err.Error() + "**\n\n[Start over](" + webPath + ")\n"
	}
	if _, sent := q["orders"]; sent && !g.over() {
		orders, problem := view.ReadOrders(q, g.world)
		if problem != "" {
			return battle(g, nil, q, problem)
		}
		if err := g.step(orders); err != nil {
			return battle(g, nil, q, err.Error())
		}
		q = nil
	}
	if q.Get("auto") == "1" {
		for !g.over() {
			if err := g.step(g.suggest()); err != nil {
				return battle(g, nil, nil, err.Error())
			}
		}
	}
	if q.Get("suggest") == "1" && !g.over() {
		q = url.Values{"orders": {g.suggest()}, "numbers": q["numbers"]}
	}
	return battle(g, nil, q, "")
}

// battle shows a battle after its last turn. A recorded battle (r set) shows
// no form.
func battle(g *game, r *record, q url.Values, problem string) string {
	t := len(g.moves)
	var b strings.Builder
	if r != nil {
		b.WriteString("# Battle #" + strconv.Itoa(r.id) + " · turn " + strconv.Itoa(t) + " of " + strconv.Itoa(turns) + "\n\n")
		nav := "Recorded by `" + r.player.String() + "` on seed `" + r.seed + "`. [Arena](" + webPath + ")"
		turnLink := webPath + ":game/" + strconv.Itoa(r.id) + "/"
		if t > 1 {
			nav += " · [← Turn " + strconv.Itoa(t-1) + "](" + turnLink + strconv.Itoa(t-1) + ")"
		}
		if t < len(splitMoves(r.moves)) {
			nav += " · [Turn " + strconv.Itoa(t+1) + " →](" + turnLink + strconv.Itoa(t+1) + ")"
		}
		b.WriteString(nav + "\n\n")
	} else {
		b.WriteString("# Arena · turn " + strconv.Itoa(t) + " of " + strconv.Itoa(turns) + "\n\n")
		b.WriteString("Seed `" + g.seed + "` · [Link to this battle](" + webPath + ":" + g.path() + ") · [Arena](" + webPath + ")\n\n")
	}

	b.WriteString("| | Player | Hexes | Gold | Score |\n|---|---|---:|---:|---:|\n")
	for p := you; p <= 1+bots; p++ {
		pl := g.world.Player(p)
		b.WriteString("| " + view.Swatch(p) + " | " + name(p) + " | " + strconv.Itoa(pl.Tiles) + " | " + strconv.Itoa(pl.Gold) +
			" | " + strconv.Itoa(pl.Score) + " |\n")
	}
	b.WriteString("\n")

	var changed []bool
	if g.before != nil {
		_, changed = view.Changes(g.before, g.world, name)
	}
	b.WriteString(view.Map(g.world, changed, q.Get("numbers") == "1") + "\n\n")
	b.WriteString(view.Legend())
	if g.before != nil {
		b.WriteString(" Red borders mark the hexes the last turn changed.")
	}
	b.WriteString("\n\n")

	if t > 0 {
		b.WriteString(lastTurn(g))
	}
	if g.over() {
		b.WriteString(result(g, r))
	} else if r == nil {
		b.WriteString(orderForm(g, q, problem))
	}
	return b.String()
}

// lastTurn tells what the last turn did, fights in full.
func lastTurn(g *game) string {
	var b strings.Builder
	b.WriteString("## Turn " + strconv.Itoa(len(g.moves)) + "\n\n")
	var fights []engine.Event
	for k, ev := range g.events {
		b.WriteString(strconv.Itoa(k+1) + ". " + view.Event(g.world, ev, name) + "\n")
		if view.IsFight(ev) {
			fights = append(fights, ev)
		}
	}
	if len(g.events) == 0 {
		b.WriteString("Nothing happened.\n")
	}
	for k, ev := range fights {
		b.WriteString("\n### Fight " + strconv.Itoa(k+1) + "\n\n" + view.Fight(g.before, ev, name))
	}
	if len(fights) > 0 {
		b.WriteString("\n" + view.FightNote + "\n")
	}
	return b.String() + "\n"
}

func orderForm(g *game, q url.Values, problem string) string {
	var b strings.Builder
	t := len(g.moves) + 1
	b.WriteString("## Your orders for turn " + strconv.Itoa(t) + "\n\n")
	if problem != "" {
		b.WriteString("**" + problem + "**\n\n")
	}
	b.WriteString(holdings(g.world) + "\n\n")
	here := webPath + ":" + g.path()
	b.WriteString("[Fill in a bot's suggestion](" + here + "?suggest=1) · [Show hex numbers](" + here + "?numbers=1) · " +
		"[Skip this turn](" + webPath + ":" + g.path() + pathSep(g) + "-) · [Let a bot finish the battle](" + here + "?auto=1)\n\n")
	b.WriteString("<gno-form path=\"" + g.path() + "\">\n")
	view.OrderFields(&b, q, g.world, loadout)
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Leave everything empty and send to sit the turn out.\n")
	return b.String()
}

// pathSep is what goes between a battle's path and one more move.
func pathSep(g *game) string {
	if len(g.moves) == 0 {
		return "/"
	}
	return "_"
}

// holdings lists the person's hexes, armies first, with their neighbours.
func holdings(w *engine.World) string {
	var armies, rest []string
	for h := 0; h < w.NumTiles(); h++ {
		tile := w.Tile(h)
		if tile.Owner != you {
			continue
		}
		if tile.Units.Total() == 0 {
			rest = append(rest, strconv.Itoa(h))
			continue
		}
		line := "- Hex " + strconv.Itoa(h)
		if tile.Building != engine.NoBuilding {
			line += " (" + view.Building(w, tile.Building) + ")"
		}
		var near []string
		for d := 0; d < engine.NumDirs; d++ {
			if n := w.Neighbor(h, d); n >= 0 && w.Tile(n).Terrain != engine.Mountain {
				near = append(near, strconv.Itoa(n))
			}
		}
		armies = append(armies, line+": "+view.Units(tile.Units)+". Next to "+strings.Join(near, ", ")+".")
	}
	if len(armies) == 0 && len(rest) == 0 {
		return "You hold nothing."
	}
	out := "You have " + strconv.Itoa(w.Player(you).Gold) + " gold. Your armies:\n\n" + strings.Join(armies, "\n")
	if len(rest) > 0 {
		out += "\n\nYour other hexes: " + strings.Join(rest, ", ") + "."
	}
	return out
}

func result(g *game, r *record) string {
	var b strings.Builder
	b.WriteString("## Result\n\n")
	pl := g.world.Player(you)
	switch {
	case pl.Tiles == 0:
		b.WriteString("You lost all your land in turn " + strconv.Itoa(len(g.moves)) + ".")
	case g.rank() == 1:
		b.WriteString("**You won** with " + strconv.Itoa(pl.Score) + " points.")
	default:
		b.WriteString("You finished " + place(g.rank()) + " of " + strconv.Itoa(1+bots) + " with " + strconv.Itoa(pl.Score) + " points.")
	}
	b.WriteString("\n\n")
	if r == nil {
		moves := joinMoves(g.moves)
		b.WriteString("Make it official: Record stores this battle on chain under your address and puts it on the arena's page.\n\n")
		b.WriteString("<gno-form exec=\"Record\">\n")
		b.WriteString("  <gno-input name=\"seed\" value=\"" + g.seed + "\" description=\"Seed\" readonly=\"true\" />\n")
		b.WriteString("  <gno-input name=\"moves\" value=\"" + moves + "\" description=\"Your orders, turn by turn\" readonly=\"true\" />\n")
		b.WriteString("</gno-form>\n\n")
	}
	b.WriteString("Turn by turn:")
	for t := 1; t <= len(g.moves); t++ {
		link := webPath + ":play/" + g.seed + "/" + joinMoves(g.moves[:t])
		if r != nil {
			link = webPath + ":game/" + strconv.Itoa(r.id) + "/" + strconv.Itoa(t)
		}
		b.WriteString(" [" + strconv.Itoa(t) + "](" + link + ")")
	}
	return b.String() + "\n"
}

func name(p int) string {
	if p == you {
		return "You"
	}
	return "House bot " + strconv.Itoa(p)
}

func place(rank int) string {
	switch rank {
	case 1:
		return "1st"
	case 2:
		return "2nd"
	case 3:
		return "3rd"
	}
	return strconv.Itoa(rank) + "th"
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
