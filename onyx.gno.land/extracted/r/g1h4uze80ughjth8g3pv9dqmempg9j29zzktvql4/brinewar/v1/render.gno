package brinewar

import (
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/svg/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const (
	cellPx    = 26
	marginPx  = 22
	listLimit = 20
	columns   = "ABCDEFGHIJ"
)

func Render(path string) string {
	switch {
	case path == "":
		return renderIndex()
	case strings.HasPrefix(path, "battle/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "battle/"))
		if err != nil {
			return notFound()
		}
		b, ok := battles.Get(key(id)).(*Battle)
		if !ok {
			return notFound()
		}
		return renderBattle(b)
	case strings.HasPrefix(path, "captain/"):
		c, ok := captainOf(address(strings.TrimPrefix(path, "captain/")))
		if !ok {
			return notFound()
		}
		return renderCaptain(c)
	default:
		return notFound()
	}
}

func notFound() string {
	return "# Not found\n\n[Back to the harbour](:)\n"
}

func name(addr address) string {
	if u := users.ResolveAddress(addr); u != nil && !u.IsDeleted() {
		return "@" + u.Name()
	}
	s := addr.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func captainLink(addr address) string {
	return ufmt.Sprintf("[%s](:captain/%s)", name(addr), addr.String())
}

func renderIndex() string {
	var sb strings.Builder
	sb.WriteString("# Brinewar\n\n")
	sb.WriteString("A naval battle where nobody can lie: every board is sealed with a Merkle root before the first shot, and this realm checks a proof for every answer.\n\n")
	sb.WriteString("## Battles\n\n")
	shown := 0
	battles.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Battle)
		sb.WriteString(ufmt.Sprintf("- [Battle #%d](:battle/%d) · %s · %s\n", b.ID, b.ID, statusLine(b), sidesLine(b)))
		shown++
		return shown >= listLimit
	})
	if shown == 0 {
		sb.WriteString("No battles yet.\n")
	}
	sb.WriteString("\n## Captains\n\n| Captain | Rank | XP | Wins | Losses |\n|---|---|---|---|---|\n")
	captains.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Captain)
		sb.WriteString(ufmt.Sprintf("| %s | %s | %d | %d | %d |\n", captainLink(c.Addr), Ranks[rankOf(c.XP)].Title, c.XP, c.Wins, c.Losses))
		return false
	})
	return sb.String()
}

func sidesLine(b *Battle) string {
	if b.Sides[1].Captain == "" {
		return name(b.Sides[0].Captain) + " is waiting for a rival"
	}
	return name(b.Sides[0].Captain) + " vs " + name(b.Sides[1].Captain)
}

func statusLine(b *Battle) string {
	switch b.Status {
	case Waiting:
		if b.Private {
			return "invite only"
		}
		return "open"
	case Playing:
		return ufmt.Sprintf("in progress, %d shots", b.Shots)
	case Revealing:
		return "fleet sunk, waiting for the winner to reveal"
	case Finished:
		return ufmt.Sprintf("won by %s (%s)", name(b.Sides[b.Winner].Captain), reasonName(b.Reason))
	default:
		return "withdrawn"
	}
}

func renderBattle(b *Battle) string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Battle #%d\n\n**%s**\n\n", b.ID, statusLine(b)))
	if b.Status == Playing {
		sb.WriteString(turnLine(b))
	}
	sb.WriteString("<gno-columns>\n")
	for i := range b.Sides {
		s := b.Sides[i]
		if i == 1 {
			sb.WriteString("\n<gno-columns-sep>\n\n")
		}
		if s.Captain == "" {
			sb.WriteString("### Empty seat\n\nWaiting for a captain to seal a board and join.\n")
			continue
		}
		sb.WriteString(ufmt.Sprintf("### %s\n\n", captainLink(s.Captain)))
		sb.WriteString(boardSVG(s).Render(ufmt.Sprintf("Board of %s", name(s.Captain))))
		sb.WriteString(ufmt.Sprintf("\n\nHits taken %d/%d · %s\n\nSealed root `%s`\n", s.Hits, FleetCells, revealLine(s), s.Root.String()))
	}
	sb.WriteString("\n</gno-columns>\n\n")
	if b.Status == Playing && b.Pending == NoCell {
		sb.WriteString(ufmt.Sprintf("<gno-form exec=\"Fire\">\n  <gno-input name=\"id\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"cell\" type=\"number\" placeholder=\"Cell 0-99 (row × 10 + column)\" />\n</gno-form>\n\n", b.ID))
	}
	sb.WriteString("Answers need a Merkle proof from the captain's own browser, so they are sent by the game client, not from this page.\n\n[Back to the harbour](:)\n")
	return sb.String()
}

func turnLine(b *Battle) string {
	if b.Pending != NoCell {
		return ufmt.Sprintf("%s fired at **%s**; %s must answer with a proof before block %d.\n\n", name(b.Sides[b.Shooter].Captain), cellName(b.Pending), name(b.Sides[1-b.Shooter].Captain), b.Deadline)
	}
	return ufmt.Sprintf("%s to fire before block %d.\n\n", name(b.Sides[b.Shooter].Captain), b.Deadline)
}

func revealLine(s Side) string {
	switch {
	case !s.Revealed:
		return "board still sealed"
	case s.Valid:
		return "board revealed, fleet legal"
	default:
		return "board revealed, fleet ILLEGAL"
	}
}

func cellName(cell int) string {
	return string(columns[cell%seabed.Size]) + strconv.Itoa(cell/seabed.Size+1)
}

func boardSVG(s Side) *svg.Canvas {
	size := marginPx + cellPx*seabed.Size + 4
	c := svg.NewCanvas(size, size)
	c.Append(svg.NewRectangle(0, 0, size, size, "#0b2230"))
	for i := 0; i < seabed.Size; i++ {
		c.Append(svg.NewText(marginPx+i*cellPx+cellPx/2-4, 15, string(columns[i]), "#9fc3d1"))
		c.Append(svg.NewText(2, marginPx+i*cellPx+cellPx/2+5, strconv.Itoa(i+1), "#9fc3d1"))
	}
	for i := 0; i < seabed.Cells; i++ {
		x := marginPx + (i%seabed.Size)*cellPx
		y := marginPx + (i/seabed.Size)*cellPx
		fill := "#14506e"
		if s.Revealed && s.Fleet[i] == '1' {
			fill = "#c9a86a"
		}
		c.Append(svg.NewRectangle(x+1, y+1, cellPx-2, cellPx-2, fill))
		switch s.Marks[i] {
		case Hit:
			c.Append(svg.NewCircle(x+cellPx/2, y+cellPx/2, cellPx/3, "#ff6a3d"))
		case Miss:
			c.Append(svg.NewCircle(x+cellPx/2, y+cellPx/2, cellPx/8, "#e8f3f2"))
		}
	}
	return c
}

func renderCaptain(c *Captain) string {
	r := rankOf(c.XP)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# %s\n\n**%s**, commands a %s\n\n", name(c.Addr), Ranks[r].Title, Ranks[r].Ship))
	sb.WriteString(ufmt.Sprintf("| XP | Wins | Losses | Battles | Gold |\n|---|---|---|---|---|\n| %d | %d | %d | %d | %d |\n\n", c.XP, c.Wins, c.Losses, c.Battles, Gold.BalanceOf(c.Addr)))
	if r+1 < len(Ranks) {
		sb.WriteString(ufmt.Sprintf("Next rank: %s at %d XP.\n\n", Ranks[r+1].Title, Ranks[r+1].MinXP))
	}
	sb.WriteString("[Back to the harbour](:)\n")
	return sb.String()
}
