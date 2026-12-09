package pages

import (
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// Badge is a place earned in a finished season.
type Badge struct {
	Owner  address
	Season int
	Rank   int
	Score  int
}

// Title names a badge by its place.
func (bg Badge) Title() string {
	switch bg.Rank {
	case 1:
		return "🏆 Champion"
	case 2:
		return "🥈 Second"
	case 3:
		return "🥉 Third"
	}
	return "🎖 Best person, " + Ordinal(bg.Rank)
}

// Line describes a badge in one line, with a link to its season.
func (bg Badge) Line(base string) string {
	return bg.Title() + " of [season " + strconv.Itoa(bg.Season) + "](" + base + ":season/" + strconv.Itoa(bg.Season) + "), " +
		strconv.Itoa(bg.Score) + " points"
}

// Badges is the page of every badge, newest first.
func Badges(base string, podium int, badges []Badge) string {
	var b strings.Builder
	b.WriteString("# Badges\n\n[Back to the map](" + base + ")\n\n")
	b.WriteString("At the end of each season the top " + strconv.Itoa(podium) + " places earn a badge, and the best-placed person " +
		"earns one even when house bots fill the podium. Badges are soulbound: the realm keeps them under the player's address " +
		"and has no function that moves them.\n\n")
	if len(badges) == 0 {
		return b.String() + "No season has ended yet.\n"
	}
	b.WriteString("| Season | Badge | Address | Score |\n|---:|---|---|---:|\n")
	for i := len(badges) - 1; i >= 0; i-- {
		bg := badges[i]
		b.WriteString("| [" + strconv.Itoa(bg.Season) + "](" + base + ":season/" + strconv.Itoa(bg.Season) + ") | " + bg.Title() +
			" | `" + bg.Owner.String() + "` | " + strconv.Itoa(bg.Score) + " |\n")
	}
	return b.String()
}

// Season is the page of a finished season: its final map and standings.
// holders has the address of each seat's holder, "" for a house bot.
func Season(base string, number, turns, people int, hash string, final *engine.World, holders []address, badges []Badge) string {
	var b strings.Builder
	b.WriteString("# Season " + strconv.Itoa(number) + "\n\n[Back to the map](" + base + ") · [All badges](" + base + ":badges)\n\n")
	b.WriteString(view.Plural(turns, "turn", "turns") + ", " + view.Plural(people, "person", "people") + " besides the house bots. " +
		"Final world hash `" + hash[:16] + "`; the next season's map was drawn from it.\n\n")
	b.WriteString("## The final map\n\n" + view.Map(final, nil, false) + "\n\n")
	b.WriteString("## Final standings\n\n| Rank | Player | Hexes | Score | Badge |\n|---:|---|---:|---:|---|\n")
	for i, p := range Ranking(final) {
		name := "House bot " + strconv.Itoa(p)
		if holders[p-1] != "" {
			name = "Player " + strconv.Itoa(p) + " `" + Short(holders[p-1]) + "`"
		}
		won := ""
		for _, bg := range badges {
			if bg.Season == number && bg.Owner == holders[p-1] && bg.Rank == i+1 {
				won = bg.Title()
			}
		}
		pl := final.Player(p)
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + view.Swatch(p) + " " + name + " | " + strconv.Itoa(pl.Tiles) + " | " +
			strconv.Itoa(pl.Score) + " | " + won + " |\n")
	}
	return b.String()
}
