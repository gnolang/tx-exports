package world

import (
	"encoding/hex"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

const (
	webPath    = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v5"
	enginePath = "/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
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
	switch route {
	case "plugins":
		return pages.Plugins(webPath, rules, addedBy, pluginTypes)
	case "badges":
		return pages.Badges(webPath, podium, badges)
	}
	s := current
	if s == nil {
		return "# Hexhold season world\n\nThe first season starts with the first crank, in a minute or two. " +
			"Meanwhile, try the quick arena: same engine, no waiting.\n"
	}
	switch {
	case route == "", route == "player", route == "turn", route == "season": // gnoweb links each part of a path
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
			view.Map(s.world, nil, true) + "\n"
	case route == "orders":
		return ordersPage(s, query)
	case parts[0] == "season" && len(parts) == 2:
		if n, err := strconv.Atoi(parts[1]); err == nil {
			return seasonPage(n)
		}
	}
	return "# Not found\n\n[Back to the map](" + webPath + ")\n"
}

func home(s *season) string {
	var b strings.Builder
	b.WriteString("# Hexhold · season " + strconv.Itoa(s.number) + "\n\n")
	b.WriteString("A territory war on a shared hex map. Hidden orders, one move per epoch, every turn replayable.\n\n")
	b.WriteString(s.clock(time.Now().Unix()) + "\n\n")
	b.WriteString(view.Map(s.world, nil, false) + "\n\n")
	b.WriteString(view.Legend() + " The [numbered map](" + webPath + ":map) shows every hex index.\n\n")

	b.WriteString("## Players\n\n")
	b.WriteString(strconv.Itoa(len(s.seats)) + " of " + strconv.Itoa(mapConfig.MaxPlayers) + " seats are taken. " +
		"House bots give up their seat when a newcomer finds the world full, and so does a player who has not played for " +
		pages.Duration(idleSeconds) + ".\n\n")
	if len(s.seats) == 0 {
		b.WriteString("Nobody has joined yet. [Join](" + webPath + "$help&func=Join) and the map is yours.\n\n")
	} else {
		b.WriteString("| | Player | Hexes | Gold | Score | Shield |\n|---|---|---:|---:|---:|---:|\n")
		for _, p := range pages.Ranking(s.world) {
			pl := s.world.Player(p)
			shield := "-"
			if pl.Shield > 0 {
				shield = strconv.Itoa(pl.Shield) + " epochs"
			}
			b.WriteString("| " + view.Swatch(p) + " | [" + s.name(p) + "](" + webPath + ":player/" + strconv.Itoa(p) + ")" + s.mark(p) + " | " +
				strconv.Itoa(pl.Tiles) + " | " + strconv.Itoa(pl.Gold) + " | " + strconv.Itoa(pl.Score) + " | " + shield + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString(pages.Diplomacy(webPath, noticeEpochs, s.treaties, s.offers, s.breaches, s.names()))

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
			line += view.Plural(strings.Count(e.orders, "\n"), "player", "players") + " moved, " +
				view.Plural(e.fights, "fight", "fights") + ", " + view.Plural(e.captures, "capture", "captures")
		}
		b.WriteString(line + "\n")
	}
	if shown == 0 {
		b.WriteString("No turn has been resolved yet.\n")
	}

	b.WriteString("\n" + pages.HowToPlay(webPath, mapConfig.Shield))

	if len(past) > 0 {
		b.WriteString("\n## Past seasons\n\nThe winners keep soulbound [badges](" + webPath + ":badges).\n\n")
		for i := len(past) - 1; i >= 0; i-- {
			r := past[i]
			line := "- [Season " + strconv.Itoa(r.number) + "](" + webPath + ":season/" + strconv.Itoa(r.number) + "): " + view.Plural(r.turns, "turn", "turns") + ", " + view.Plural(r.players, "player", "players")
			switch {
			case r.winner != "":
				line += ", won by `" + pages.Short(r.winner) + "` with " + strconv.Itoa(r.score) + " points"
			case r.leader != "":
				line += ", won by " + r.leader + " with " + strconv.Itoa(r.score) + " points"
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
		return "The season opens in " + pages.Duration(s.start-now) + "."
	}
	out := ""
	if open <= s.turns {
		left := s.start + int64(open)*s.length - now
		out = "**Turn " + strconv.Itoa(open) + "** takes orders for " + pages.Duration(left) + " more"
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
		return pages.Fight(webPath, t, fight, before, events, s.names())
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
	if lines := pages.Breaches(webPath, t, 0, s.breaches, s.names()); lines != "" {
		b.WriteString("**Treaties broken this turn**\n\n" + lines + "\n")
	}

	b.WriteString(pages.Turn(webPath, t, before, after, events, s.names()))
	return b.String()
}

func playerPage(s *season, p int) string {
	pl := s.world.Player(p)
	var b strings.Builder
	b.WriteString("# " + s.name(p) + "\n\n[Back to the map](" + webPath + ")\n\n")
	if st := s.seats[p-1]; st.bot() {
		b.WriteString("A house bot. Its orders are computed in the crank and shown with each turn. " +
			"It gives up this seat to the next newcomer who finds the world full.\n\n")
	} else {
		b.WriteString("Address `" + st.owner.String() + "`, last played " + pages.Duration(time.Now().Unix()-st.seen) + " ago. " +
			"[Write orders](" + webPath + ":orders?player=" + strconv.Itoa(p) + ")\n\n")
		for _, bg := range badgesOf(st.owner) {
			b.WriteString("- " + bg.Line(webPath) + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(pages.Relations(webPath, p, s.treaties, s.breaches, s.names()))
	b.WriteString("| Hexes | Gold | Income | Upkeep | Score | Points per epoch | Shield |\n|---:|---:|---:|---:|---:|---:|---:|\n")
	b.WriteString("| " + strconv.Itoa(pl.Tiles) + " | " + strconv.Itoa(pl.Gold) + " | " + strconv.Itoa(pl.Income) + " | " +
		strconv.Itoa(pl.Upkeep) + " | " + strconv.Itoa(pl.Score) + " | " + strconv.Itoa(pl.Points) + " | " + strconv.Itoa(pl.Shield) + " |\n\n")
	if pl.Tiles == 0 {
		b.WriteString("This player has no land left and can [join](" + webPath + "$help&func=Join) again to start over.\n")
		return b.String()
	}
	b.WriteString(pages.Hexes(s.world, p))
	return b.String()
}

// name is what player p is called now. A seat that changed hands is named for
// its current holder, in old replays too.
func (s *season) name(p int) string {
	if p <= len(s.seats) && s.seats[p-1].bot() {
		return "House bot " + strconv.Itoa(p)
	}
	return "Player " + strconv.Itoa(p)
}

// names gives the view package every player's name, looked up once.
func (s *season) names() view.Names {
	list := make([]string, len(s.seats)+1)
	for p := 1; p <= len(s.seats); p++ {
		list[p] = s.name(p)
	}
	return func(p int) string { return list[p] }
}

// ordersPage is the order helper for the player the query names.
func ordersPage(s *season, query string) string {
	q, _ := url.ParseQuery(query)
	p, err := strconv.Atoi(q.Get("player"))
	if err != nil || p < 1 || p > len(s.seats) || s.seats[p-1].bot() {
		p = 0
	}
	army, name := loadout, ""
	if p > 0 {
		army, name = s.world.Player(p).Loadout, s.name(p)
	}
	open := s.epoch()
	seal := func(orders, salt string) string { return Commitment(open, p, orders, salt) }
	return pages.Orders(webPath, s.world, open, p, name, army, query, seal)
}
