package hub

import (
	"strconv"
	"strings"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
)

const selfPath = "gno.land/r/nym-tavernheist001/hub/v0"

// Render routes:
//
//	""                       the cellar (add ?player=g1... to light your casks)
//	"player/<g1addr>"        a player's trophy shelf
//	"seal/<g1addr>/<slug>"   one trophy seal
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "" || route == "/":
		return renderHome(queryPlayer(query))
	case len(parts) == 2 && parts[0] == "player":
		return renderPlayer(address(parts[1]))
	case len(parts) == 3 && parts[0] == "seal":
		return renderSeal(address(parts[1]), parts[2])
	}
	return "# Wrong door\n\nThere's nothing down that passage. [Back to the cellar](" + heistkit.WebPath(selfPath) + ")\n"
}

func queryPlayer(q string) address {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, "player=") {
			if a := address(strings.TrimPrefix(kv, "player=")); a.IsValid() {
				return a
			}
		}
	}
	return ""
}

func ordered() []*level {
	out := []*level{}
	levels.Iterate("", "", func(_ string, v any) bool {
		l := v.(*level)
		i := len(out)
		out = append(out, l)
		for i > 0 && out[i-1].order > l.order {
			out[i] = out[i-1]
			i--
		}
		out[i] = l
		return false
	})
	return out
}

func renderHome(player address) string {
	var b strings.Builder
	b.WriteString("# The Tavern Cellar\n\n")
	b.WriteString("Every cask down here is locked, and every lock has a flaw. Pick one, get your own instance, ")
	b.WriteString("write an attacker realm, drain it, and the Barkeep stamps a wax seal into the ledger.\n\n")

	ls := ordered()
	labels, lit := make([]string, len(ls)), make([]bool, len(ls))
	for i, l := range ls {
		labels[i] = l.title
		lit[i] = player != "" && HasSolved(player, l.slug)
	}
	b.WriteString(heistkit.Image("The cellar: one cask per level", heistkit.CellarMap(labels, lit)) + "\n\n")
	if player != "" {
		b.WriteString("Showing casks tapped by " + heistkit.Code(player.String()) + ". See the [trophy shelf](" + heistkit.WebPath(selfPath) + ":player/" + player.String() + ")\n\n")
	} else {
		b.WriteString("Add `?player=<your g1 address>` to this page to light the casks you've tapped.\n\n")
	}

	b.WriteString("## The casks\n\n| # | Cask | Threat | Review guide | Solves |\n|---|---|---|---|---|\n")
	for _, l := range ls {
		b.WriteString("| " + heistkit.Numeral(l.order) + " | [" + heistkit.Cell(l.title) + "](" + heistkit.WebPath(l.path) + ") | " +
			heistkit.Cell(l.threat) + " | " + heistkit.Cell(l.qc) + " | " + strconv.Itoa(l.solves) + " |\n")
	}

	b.WriteString("\n## Wanted\n\n")
	if board.Size() == 0 {
		b.WriteString("No one has robbed the tavern yet. The Barkeep is suspicious of that.\n")
	} else {
		b.WriteString("| Rank | Thief | Casks |\n|---|---|---|\n")
		rank := 0
		board.Iterate("", "", func(_ string, v any) bool {
			rank++
			a := v.(string)
			b.WriteString("| " + strconv.Itoa(rank) + " | [" + heistkit.Cell(short(a)) + "](" + heistkit.WebPath(selfPath) + ":player/" + a + ") | " +
				strconv.Itoa(len(Solves(address(a)))) + " |\n")
			return rank >= 10
		})
	}

	b.WriteString("\n## Recent heists\n\n")
	if len(recent) == 0 {
		b.WriteString("Quiet night.\n")
	}
	for i := len(recent) - 1; i >= 0; i-- {
		h := recent[i]
		b.WriteString("- block " + strconv.FormatInt(h.height, 10) + ": " + heistkit.Code(short(h.player.String())) + " tapped **" + heistkit.Text(titleOf(h.slug)) + "**\n")
	}
	return b.String()
}

func renderPlayer(addr address) string {
	if !addr.IsValid() {
		return "# Unknown thief\n\nThat isn't a gno.land address.\n"
	}
	var b strings.Builder
	b.WriteString("# Trophy shelf\n\n" + heistkit.Code(addr.String()) + "\n\n")
	rank := Rank(addr)
	if rank == 0 {
		b.WriteString("No seals yet. The cellar is that way: [descend](" + heistkit.WebPath(selfPath) + ")\n")
		return b.String()
	}
	b.WriteString("Rank **" + strconv.Itoa(rank) + "** of " + strconv.Itoa(board.Size()) + "\n\n")
	for _, l := range ordered() {
		if HasSolved(addr, l.slug) {
			b.WriteString(heistkit.Image("Seal of "+l.title, heistkit.Seal(l.order, l.slug, addr)) + " ")
		}
	}
	b.WriteString("\n")
	return b.String()
}

func renderSeal(addr address, slug string) string {
	v := levels.Get(slug)
	if !addr.IsValid() || v == nil || !HasSolved(addr, slug) {
		return "# No such seal\n"
	}
	l := v.(*level)
	return "# " + heistkit.Text(l.title) + "\n\n" + heistkit.Image("Seal of "+l.title, heistkit.Seal(l.order, l.slug, addr)) + "\n\nTapped by " + heistkit.Code(addr.String()) + "\n"
}

func titleOf(slug string) string {
	if v := levels.Get(slug); v != nil {
		return v.(*level).title
	}
	return slug
}

func short(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}
