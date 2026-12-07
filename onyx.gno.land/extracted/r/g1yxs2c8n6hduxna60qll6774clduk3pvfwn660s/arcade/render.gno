package arcade

import (
	"strconv"
	"strings"
)

// Badge tiers by best single-run points.
var tiers = []struct {
	Name   string
	Points int
}{
	{"Platinum", 20000},
	{"Gold", 8000},
	{"Silver", 3000},
	{"Bronze", 1000},
}

// ScoreBadge returns the tier of a pilot's best run (by points), or "" if none yet.
func ScoreBadge(points int) string {
	for _, t := range tiers {
		if points >= t.Points {
			return t.Name
		}
	}
	return ""
}

// Render shows the Ranks at "" and one pilot's card at "pilot/<address>".
func Render(path string) string {
	if strings.HasPrefix(path, "pilot/") {
		return renderPilot(address(strings.TrimPrefix(path, "pilot/")))
	}
	return renderBoard()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Skimlark Ranks\n\n")
	b.WriteString("Fly through five zones, dodge close for +50, and every run you submit is recorded here, verified on-chain.\n\n")
	b.WriteString("**" + strconv.Itoa(pilots.Size()) + "** pilots · **" + strconv.Itoa(total.Runs) + "** runs · **" +
		strconv.Itoa(total.Meters) + "** metres flown · **" + strconv.Itoa(total.Quests) + "** season quests completed\n\n")
	if paused {
		b.WriteString("> Submissions are paused right now.\n\n")
	}
	if board.Size() == 0 {
		b.WriteString("No runs yet. Be the first on the board.\n")
		return b.String()
	}
	b.WriteString("| # | Pilot | Points | Best distance | Streak | Badge |\n|---|---|---|---|---|---|\n")
	i := 0
	board.Iterate("", "", func(_ string, v any) bool {
		i++
		p := get(v.(address))
		b.WriteString("| " + strconv.Itoa(i) + " | " + pilotLink(p) + " | " + strconv.Itoa(p.Best) + " | " +
			strconv.Itoa(p.BestMeters) + " m | " + strconv.Itoa(p.Streak) + " | " + ScoreBadge(p.Best) + " |\n")
		return i >= BoardSize
	})
	return b.String()
}

func renderPilot(addr address) string {
	p := get(addr)
	if p == nil {
		return "# Unknown pilot\n\nThis address has not flown yet.\n\n[Back to the Ranks](./arcade)\n"
	}
	var b strings.Builder
	b.WriteString("# " + displayName(p) + "\n\n")
	if badge := ScoreBadge(p.Best); badge != "" {
		b.WriteString("**" + badge + "** badge\n\n")
	}
	rank := "unranked"
	if r := RankOf(addr); r > 0 {
		rank = "#" + strconv.Itoa(r)
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Rank | " + rank + " |\n")
	if p.BestRank > 0 {
		b.WriteString("| Best rank ever | #" + strconv.Itoa(p.BestRank) + " |\n")
	}
	b.WriteString("| Best run | " + strconv.Itoa(p.Best) + " points (" + strconv.Itoa(p.BestMeters) + " m) |\n")
	b.WriteString("| Runs | " + strconv.Itoa(p.Runs) + " |\n")
	b.WriteString("| Total distance | " + strconv.Itoa(p.Meters) + " m |\n")
	b.WriteString("| Near misses | " + strconv.Itoa(p.NearMisses) + " |\n")
	b.WriteString("| Streak | " + strconv.Itoa(p.Streak) + " days (best " + strconv.Itoa(p.BestStreak) + ") |\n")
	if p.LastPilot != "" {
		b.WriteString("| Last ship | " + p.LastPilot + " |\n")
	}
	if p.Quests != nil {
		b.WriteString("| Season quests | " + strconv.Itoa(p.Quests.Size()) + " |\n")
	}
	if list := BadgesFor(p); len(list) > 0 {
		b.WriteString("\n## Badges (" + strconv.Itoa(len(list)) + ")\n\n| Badge | Tier | Value |\n|---|---|---|\n")
		for _, bd := range list {
			b.WriteString("| " + bd.Name + " | " + TierNames[bd.Tier] + " | " + strconv.Itoa(bd.Value) + " |\n")
		}
	}
	b.WriteString("\nAddress: `" + addr.String() + "`\n\n[Back to the Ranks](./arcade)\n")
	return b.String()
}

func displayName(p *Pilot) string {
	if p.Name != "" {
		return p.Name
	}
	s := p.Addr.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func pilotLink(p *Pilot) string {
	return "[" + displayName(p) + "](./arcade:pilot/" + p.Addr.String() + ")"
}
