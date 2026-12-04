package nauarch

import (
	"encoding/base64"
	"strconv"
	"strings"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const (
	cellPx    = 26
	marginPx  = 22
	listLimit = 20
	columns   = "ABCDEFGHIJ"
	floorPx   = 14
	towerPx   = 60
	maxFloors = 24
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
		b, ok := find(id)
		if !ok {
			return notFound()
		}
		return renderBattle(b)
	case path == "admiralty":
		return renderAdmiralty()
	case path == "season":
		return renderSeason(seasonNow())
	case strings.HasPrefix(path, "season/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "season/"))
		if err != nil || n < 0 || n > seasonNow() {
			return notFound()
		}
		return renderSeason(n)
	case path == "relics":
		return renderCatalog()
	case strings.HasPrefix(path, "relic/"):
		return renderRelic(strings.TrimPrefix(path, "relic/"))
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

func link(text string, path string) string {
	if path == "" {
		return "[" + text + "](" + home + ")"
	}
	return "[" + text + "](" + home + ":" + path + ")"
}

func backLink() string {
	return link("Back to the harbour", "") + "\n"
}

func notFound() string {
	return "# Not found\n\n" + backLink()
}

func name(addr address) string {
	if u := users.ResolveAddress(addr); u != nil && !u.IsDeleted() {
		return "@" + u.Name()
	}
	if c, ok := captainOf(addr); ok && c.Nick != "" {
		return c.Nick
	}
	s := addr.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func captainLink(addr address) string {
	return link(name(addr), "captain/"+addr.String())
}

func renderIndex() string {
	var sb strings.Builder
	sb.WriteString("# Nauarch\n\n")
	sb.WriteString("A naval battle where nobody can lie: every board is sealed with a Merkle root before the first shot, and this realm checks a proof for every answer.\n\n")
	if nauarch != "" {
		sb.WriteString(ufmt.Sprintf("## The Nauarch\n\n%s holds **%d gold** in his treasury. Facing the admiral himself costs %d gold, or all you hold if that is less, and a win that counts pays %d; every captain starts with Lieutenant Brack. %s\n\n", captainLink(nauarch), Treasury(), EntryFee(), Bounty(), link("Admiralty map", "admiralty") + " · " + link("This season", "season") + " · " + link("Relics", "relics")))
		sb.WriteString("His captains stand between you and him. Beat each one to face the next (pass the tier number to ChallengeNauarch):\n\n| Tier | Captain | Entry | Bounty |\n|---|---|---|---|\n")
		for i, tier := range Tiers {
			sb.WriteString(ufmt.Sprintf("| %d | %s | %d | %d |\n", i, tier.Name, TierEntry(i), TierBounty(i)))
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## Battles\n\n")
	shown := 0
	battles.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Battle)
		sb.WriteString("- " + link("Battle #"+strconv.Itoa(b.ID), "battle/"+strconv.Itoa(b.ID)) + " · " + statusLine(b) + " · " + sidesLine(b) + "\n")
		shown++
		return shown >= listLimit
	})
	if shown == 0 {
		sb.WriteString("No battles yet.\n")
	}
	sb.WriteString(ufmt.Sprintf("\n## Captains\n\n%d enlisted, up to %d listed by address. The Nauarch plays every rung of his side and is not ranked among them.\n\n| Captain | Rank | Tower | XP | Wins | Losses |\n|---|---|---|---|---|---|\n", enlistedCaptains(), listLimit))
	rows := 0
	captains.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Captain)
		if c.Addr == nauarch {
			return false
		}
		sb.WriteString(ufmt.Sprintf("| %s | %s | %d floors | %d | %d | %d |\n", captainLink(c.Addr), Ranks[rankOf(c.XP)].Title, c.Wins, c.XP, c.Wins, c.Losses))
		rows++
		return rows >= listLimit
	})
	return sb.String()
}

func sidesLine(b *Battle) string {
	if b.Sides[1].Captain == "" && b.VsNauarch {
		return name(b.Sides[0].Captain) + " is waiting for " + Tiers[b.Tier].Name
	}
	if b.Sides[1].Captain == "" {
		return name(b.Sides[0].Captain) + " is waiting for a rival"
	}
	return sideName(b, 0) + " vs " + sideName(b, 1)
}

func sideName(b *Battle, seat int) string {
	if b.VsNauarch && seat == 1 {
		return Tiers[b.Tier].Name
	}
	return name(b.Sides[seat].Captain)
}

func statusLine(b *Battle) string {
	switch b.Status {
	case Waiting:
		if b.VsNauarch {
			return "waiting for the Nauarch's side"
		}
		if b.Private {
			return "invite only"
		}
		return "open"
	case Playing:
		return ufmt.Sprintf("in progress, %d shots", b.Shots)
	case Revealing:
		return ufmt.Sprintf("%s must reveal a legal fleet to keep the win (%s)", sideName(b, b.Winner), reasonName(b.Reason))
	case Finished:
		if !b.scored() {
			return ufmt.Sprintf("no contest, %s left after %d shots", sideName(b, 1-b.Winner), b.Shots)
		}
		return ufmt.Sprintf("won by %s (%s)", sideName(b, b.Winner), reasonName(b.Reason))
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
		s := &b.Sides[i]
		if i == 1 {
			sb.WriteString("\n<gno-columns-sep>\n\n")
		}
		if s.Captain == "" && b.VsNauarch {
			sb.WriteString("### " + Tiers[b.Tier].Name + "\n\nReserved for the Nauarch's side, which joins and seals its board.\n")
			continue
		}
		if s.Captain == "" {
			sb.WriteString("### Empty seat\n\nWaiting for a captain to seal a board and join.\n")
			continue
		}
		if b.VsNauarch && i == 1 {
			sb.WriteString("### " + Tiers[b.Tier].Name + " (" + captainLink(s.Captain) + ")\n\n")
		} else {
			sb.WriteString("### " + captainLink(s.Captain) + "\n\n")
		}
		sb.WriteString(image(boardSVG(s), "Board of "+sideName(b, i)))
		sb.WriteString(ufmt.Sprintf("\n\nHits taken %d/%d · %s\n\nSealed root `%s`\n", s.Hits, FleetCells, revealLine(s), s.Root.String()))
	}
	sb.WriteString("\n</gno-columns>\n\n")
	if b.Status == Playing && b.Pending == NoCell {
		sb.WriteString(ufmt.Sprintf("<gno-form exec=\"Fire\">\n  <gno-input name=\"id\" type=\"number\" value=\"%d\" readonly=\"true\" />\n  <gno-input name=\"cell\" type=\"number\" placeholder=\"Cell 0-99: A1 is 0, J1 is 9, A2 is 10, J10 is 99\" />\n</gno-form>\n\n", b.ID))
	}
	sb.WriteString("Each side answers with a Merkle proof from its own client (a captain's browser, or the Nauarch's agent), so answers are not sent from this page.\n\n" + backLink())
	return sb.String()
}

func turnLine(b *Battle) string {
	if b.Pending != NoCell {
		return ufmt.Sprintf("%s fired at **%s**; %s must answer with a proof; after block %d anyone may call ClaimTimeout, which ends the battle against the late side (unscored before %d shots).\n\n", sideName(b, b.Shooter), cellName(b.Pending), sideName(b, 1-b.Shooter), b.Deadline, ScoredShots)
	}
	return ufmt.Sprintf("%s to fire; after block %d anyone may call ClaimTimeout, which ends the battle against the late side (unscored before %d shots).\n\n", sideName(b, b.Shooter), b.Deadline, ScoredShots)
}

func revealLine(s *Side) string {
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

func image(svg string, alt string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func rect(sb *strings.Builder, x, y, w, h int, fill string) {
	sb.WriteString(`<rect x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" width="` + strconv.Itoa(w) + `" height="` + strconv.Itoa(h) + `" fill="` + fill + `"/>`)
}

func circle(sb *strings.Builder, x, y, r int, fill string) {
	sb.WriteString(`<circle cx="` + strconv.Itoa(x) + `" cy="` + strconv.Itoa(y) + `" r="` + strconv.Itoa(r) + `" fill="` + fill + `"/>`)
}

func label(sb *strings.Builder, x, y int, text string) {
	sb.WriteString(`<text x="` + strconv.Itoa(x) + `" y="` + strconv.Itoa(y) + `" fill="#9fc3d1" font-size="12" font-family="sans-serif">` + text + `</text>`)
}

func open(sb *strings.Builder, w, h int) {
	sb.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="` + strconv.Itoa(w) + `" height="` + strconv.Itoa(h) + `" viewBox="0 0 ` + strconv.Itoa(w) + ` ` + strconv.Itoa(h) + `">`)
}

func boardSVG(s *Side) string {
	size := marginPx + cellPx*seabed.Size + 4
	var sb strings.Builder
	open(&sb, size, size)
	rect(&sb, 0, 0, size, size, "#0b2230")
	for i := 0; i < seabed.Size; i++ {
		label(&sb, marginPx+i*cellPx+cellPx/2-4, 15, string(columns[i]))
		label(&sb, 2, marginPx+i*cellPx+cellPx/2+5, strconv.Itoa(i+1))
	}
	for i := 0; i < seabed.Cells; i++ {
		x := marginPx + (i%seabed.Size)*cellPx
		y := marginPx + (i/seabed.Size)*cellPx
		fill := "#14506e"
		if s.Revealed && s.Fleet[i] == '1' {
			fill = "#c9a86a"
		}
		rect(&sb, x+1, y+1, cellPx-2, cellPx-2, fill)
		switch s.Marks[i] {
		case Hit:
			circle(&sb, x+cellPx/2, y+cellPx/2, cellPx/3, "#ff6a3d")
		case Miss:
			circle(&sb, x+cellPx/2, y+cellPx/2, cellPx/8, "#e8f3f2")
		}
	}
	sb.WriteString("</svg>")
	return sb.String()
}

func drawnFloors(wins int) int {
	if wins > maxFloors {
		return maxFloors
	}
	return wins
}

func towerCap(wins int) string {
	if wins > maxFloors {
		return ufmt.Sprintf(", drawn up to %d", maxFloors)
	}
	return ""
}

func percent(part, whole int) int {
	if whole <= 0 {
		return 0
	}
	return (part*200 + whole) / (whole * 2)
}

func towerSVG(floors int) string {
	floors = drawnFloors(floors)
	height := (floors+3)*floorPx + 8
	var sb strings.Builder
	open(&sb, towerPx, height)
	rect(&sb, 0, 0, towerPx, height, "#0b2230")
	base := height - 6
	rect(&sb, 6, base, towerPx-12, 6, "#c9a86a")
	for f := 0; f < floors; f++ {
		y := base - (f+1)*floorPx
		rect(&sb, 16, y, towerPx-32, floorPx-1, "#8c97a3")
		rect(&sb, towerPx/2-2, y+4, 4, 6, "#0b2230")
	}
	top := base - floors*floorPx
	rect(&sb, 12, top-4, towerPx-24, 4, "#b9c7cd")
	sb.WriteString(`<polygon points="` + strconv.Itoa(towerPx/2) + `,` + strconv.Itoa(top-floorPx-6) + ` ` + strconv.Itoa(towerPx-14) + `,` + strconv.Itoa(top-4) + ` 14,` + strconv.Itoa(top-4) + `" fill="#b02a3a"/>`)
	sb.WriteString("</svg>")
	return sb.String()
}

func renderCaptain(c *Captain) string {
	r := rankOf(c.XP)
	var sb strings.Builder
	if c.Addr == nauarch {
		return renderAdmiral(c)
	}
	sb.WriteString(ufmt.Sprintf("# %s\n\n**%s**, commands a %s\n\n", name(c.Addr), Ranks[r].Title, Ranks[r].Ship))
	sb.WriteString(image(towerSVG(c.Wins), ufmt.Sprintf("Watchtower with %d floors", drawnFloors(c.Wins))))
	sb.WriteString(ufmt.Sprintf("\n\nEvery scored win adds a floor to the captain's watchtower: %d so far%s.\n\n", c.Wins, towerCap(c.Wins)))
	sb.WriteString(ufmt.Sprintf("| XP | Wins | Losses | Battles | Gold |\n|---|---|---|---|---|\n| %d | %d | %d | %d | %d |\n\n", c.XP, c.Wins, c.Losses, c.Battles, Gold.BalanceOf(c.Addr)))
	if r+1 < len(Ranks) {
		sb.WriteString(ufmt.Sprintf("Next rank: %s at %d XP.\n\n", Ranks[r+1].Title, Ranks[r+1].MinXP))
	}
	sb.WriteString(cabinLine(c.Addr))
	sb.WriteString(backLink())
	return sb.String()
}

func renderAdmiralty() string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Admiralty map\n\nWhere captains hide their ships, charted from %d boards proven at the end of battles against the Nauarch (one per captain per day). His higher captains weigh the hottest water when they aim; Lieutenant Brack ignores the map.\n\n", boards))
	sb.WriteString(image(heatSVG(), "Admiralty heat map"))
	hot := hottest(HotCells)
	if len(hot) > 0 {
		sb.WriteString("\n\nHottest water: ")
		for i, c := range hot {
			if i > 0 {
				sb.WriteString(", ")
			}
			sb.WriteString(ufmt.Sprintf("%s %d%%", cellName(c), percent(heat[c], boards)))
		}
		sb.WriteString("\n")
	}
	sb.WriteString("\n" + backLink())
	return sb.String()
}

func heatSVG() string {
	size := marginPx + cellPx*seabed.Size + 4
	top := 1
	for _, h := range heat {
		if h > top {
			top = h
		}
	}
	var sb strings.Builder
	open(&sb, size, size)
	rect(&sb, 0, 0, size, size, "#0b2230")
	for i := 0; i < seabed.Size; i++ {
		label(&sb, marginPx+i*cellPx+cellPx/2-4, 15, string(columns[i]))
		label(&sb, 2, marginPx+i*cellPx+cellPx/2+5, strconv.Itoa(i+1))
	}
	for i := 0; i < seabed.Cells; i++ {
		x := marginPx + (i%seabed.Size)*cellPx
		y := marginPx + (i/seabed.Size)*cellPx
		rect(&sb, x+1, y+1, cellPx-2, cellPx-2, "#14506e")
		if heat[i] > 0 {
			sb.WriteString(`<rect x="` + strconv.Itoa(x+1) + `" y="` + strconv.Itoa(y+1) + `" width="` + strconv.Itoa(cellPx-2) + `" height="` + strconv.Itoa(cellPx-2) + `" fill="#ff6a3d" fill-opacity="` + strconv.Itoa(heat[i]*90/top) + `%"/>`)
		}
	}
	sb.WriteString("</svg>")
	return sb.String()
}

func enlistedCaptains() int {
	if _, ok := captainOf(nauarch); ok {
		return captains.Size() - 1
	}
	return captains.Size()
}

func renderAdmiral(c *Captain) string {
	var sb strings.Builder
	sb.WriteString("# The Nauarch\n\nThe admiral's own account. He plays every rung of his side: ")
	for i, tier := range Tiers {
		if i > 0 {
			sb.WriteString(", ")
		}
		sb.WriteString(tier.Name)
	}
	sb.WriteString(ufmt.Sprintf(". He holds no rank among the captains.\n\n| Scored battles won | Scored battles lost | Treasury |\n|---|---|---|\n| %d | %d | %d |\n\n", c.Wins, c.Losses, Treasury()))
	sb.WriteString(backLink())
	return sb.String()
}
