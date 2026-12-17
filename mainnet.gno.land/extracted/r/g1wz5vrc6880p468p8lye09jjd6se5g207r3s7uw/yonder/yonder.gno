// Package yonder is the Yonder realm: a procedural galaxy of about 640 billion star systems, whose
// every star and planet is computed on demand by the cosmos package and drawn
// by the render package. Nothing about the universe is stored.
//
// Pages are built with + concatenation rather than strings.Builder: in Gno
// the native operator is ~100x cheaper in gas.
package yonder

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
)

const realmURL = "/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder"

// startLabel is the button that sends new pilots to the home sectors, the
// middle of the map: everyone starting there meets each other, where random
// warps would scatter them across a galaxy two million cells wide.
const startLabel = "Start where the others are"

func startURL() string { return realmURL + ":galaxy/0/0" }

// blocksPerDay is about one day of 3.7-second blocks; the star of the day
// changes this often.
const blocksPerDay = 23351

// Render routes gnoweb paths to pages:
//
//	""                 home, with the star of the day
//	"galaxy/SX/SY"     a map of the 5 x 5 sectors around sector SX, SY, with
//	                   claims and landmarks (?who=ADDR adds that ship)
//	"sector/SX/SY"     a sector star map
//	"system/X/Y"       one star system, with live orbits (?speed=20 or 200
//	                   for a time-lapse)
//	"jump?x=X&y=Y"     the jump form's target
//	"warp?n=N"         a random bright star, different every block and every N
//	"guide"            how to play: wallet, GNOT, finding and claiming
//	"explorers"        the discovery leaderboard
//	"explorer/ADDR"    one explorer's logbook: rank, badges, discoveries
//	"name/X/Y"         name a star you discovered
//	"cockpit/ADDR"     an explorer's ship, fuel and the stars in reach
//	                   ("cockpit?who=" takes an address or @username)
//	"api/..."          the same data as JSON, for apps (see api.gno)
func Render(path string) string {
	route, query, _ := strings.Cut(path, "?")
	height := runtime.ChainHeight()
	if route == "api" || strings.HasPrefix(route, "api/") {
		return renderAPI(route, query, height)
	}
	if route == "" {
		return renderHome(height) + footer(height)
	}
	body, sx, sy, located := page(route, query, height)
	if body == "" {
		body = "# Lost in space\n\n" + render.Image("A small probe drifting in deep space under the words SIGNAL LOST", render.LostSVG(height)) +
			"\n\nNothing charted at `" + plain(path) + "`. The map ends here, but the universe does not.\n\n" + jumpForm()
	}
	return nav(sx, sy, located) + body + footer(height)
}

// page renders one route. It also returns the sector the page is about, if
// any, so the navigation bar can offer it; an empty body means no such page.
func page(route, query string, height int64) (body string, sx, sy int64, located bool) {
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "galaxy":
		// Opened with ?who=, the map starts at that explorer's ship.
		if a, ok := lookupExplorer(queryValue(query, "who")); ok {
			if e := explorerOf(a); e != nil {
				sx, sy := cosmos.SectorOf(e.ShipX, e.ShipY)
				return renderGalaxy(sx, sy, query, height), sx, sy, true
			}
		}
		return renderGalaxy(0, 0, query, height), 0, 0, true
	case len(parts) == 3 && parts[0] == "galaxy":
		sx, okx := parseCoord(parts[1])
		sy, oky := parseCoord(parts[2])
		if okx && oky {
			return renderGalaxy(sx, sy, query, height), sx, sy, true
		}
	case route == "guide":
		return renderGuide(), 0, 0, false
	case route == "explorers":
		return renderExplorers(), 0, 0, false
	case len(parts) == 2 && parts[0] == "explorer":
		return renderExplorer(parts[1]), 0, 0, false
	case route == "cockpit":
		return renderCockpit(queryValue(query, "who"), height), 0, 0, false
	case len(parts) == 2 && parts[0] == "cockpit":
		return renderCockpit(parts[1], height), 0, 0, false
	case len(parts) == 3 && parts[0] == "name":
		x, okx := parseCoord(parts[1])
		y, oky := parseCoord(parts[2])
		if okx && oky {
			sx, sy := cosmos.SectorOf(x, y)
			return renderName(x, y, query), sx, sy, true
		}
	case route == "warp":
		n, _ := strconv.ParseInt(queryValue(query, "n"), 10, 64)
		return renderWarp(height, n), 0, 0, false
	case route == "jump":
		x, okx := parseCoord(queryValue(query, "x"))
		y, oky := parseCoord(queryValue(query, "y"))
		if okx && oky {
			sx, sy := cosmos.SectorOf(x, y)
			if cosmos.Exists(x, y) {
				return renderSystem(x, y, height, 1, false, ""), sx, sy, true
			}
			return renderEmpty(x, y), sx, sy, true
		}
	case len(parts) == 3 && parts[0] == "sector":
		sx, okx := parseCoord(parts[1])
		sy, oky := parseCoord(parts[2])
		if okx && oky {
			return renderSector(sx, sy), sx, sy, true
		}
	case len(parts) == 3 && parts[0] == "system":
		x, okx := parseCoord(parts[1])
		y, oky := parseCoord(parts[2])
		if okx && oky {
			sx, sy := cosmos.SectorOf(x, y)
			if cosmos.Exists(x, y) {
				return renderSystem(x, y, height, parseSpeed(queryValue(query, "speed")), queryValue(query, "view") == "classic", ""), sx, sy, true
			}
			return renderEmpty(x, y), sx, sy, true
		}
	}
	return "", 0, 0, false
}

// nav is the bar at the top of every page but home: the same buttons in the
// same place, plus the sector you are in when the page has one.
func nav(sx, sy int64, located bool) string {
	out := button(realmURL, "Home", "outline") + " "
	if located {
		out += button(realmURL+":galaxy/"+itoa(sx)+"/"+itoa(sy), "Galaxy map", "outline") + " "
		out += button(realmURL+":sector/"+itoa(sx)+"/"+itoa(sy), "Sector "+itoa(sx)+", "+itoa(sy), "outline") + " "
	} else {
		out += button(realmURL+":galaxy", "Galaxy map", "outline") + " "
	}
	out += button(realmURL+":cockpit", "Cockpit", "outline") + " "
	out += button(realmURL+":explorers", "Explorers", "outline") + " "
	return out + button(realmURL+":guide", "How to play", "outline") + "\n\n"
}

func footer(height int64) string {
	return "\n\n---\n\n*Block " + itoa(height) + " · every star computed from its coordinates; only discoveries are stored · [source](" + realmURL + "$source)*\n"
}

func renderHome(height int64) string {
	star, _ := cosmos.SystemAt(featured(dayOf(height)))

	out := "# Yonder\n\n"
	out += render.Image("Yonder: a galaxy of 640 billion stars. Star of the day: "+star.Name, render.HeroScene(star, height)) + "\n\n"
	out += "**A galaxy of 640 billion stars on Gno.land.** Fly your ship, claim stars before anyone else, and the chain remembers you found them, forever. "
	out += "So far: **" + plural(discoveries.Size(), "star") + "** claimed by **" + plural(explorers.Size(), "explorer") + "**.\n\n"

	out += "## Start in 3 steps\n\n"
	out += "1. **Get a wallet** and some " + currentNetwork().coin() + ". [Show me how](" + realmURL + ":guide)\n"
	out += "2. **Claim your first star.** Pick any one; start in the middle of the map to meet the others. It takes no ship fuel, just a small fee in " + currentNetwork().coin() + ".\n"
	out += "3. **Fly to the next.** Flights use your ship's fuel, which refills by itself. Rare blue stars and living worlds score the most.\n\n"
	out += button(startURL(), startLabel, "") + " " + button(realmURL+":guide", "How to play", "outline") + " " +
		button(realmURL+":warp?n=1", "Warp to a random star", "outline") + "\n\n"
	out += todayCard(height, star)
	out += fleetSection()

	out += "## Galaxy news\n\n"
	switch {
	case len(news) > 0:
		out += newsList(6, height) + "\n"
	case len(recent) > 0:
		out += latestList()
	default:
		out += "*Quiet so far. The first star anyone claims makes the news, and sets the first record.*\n\n"
	}
	out += button(realmURL+":explorers", "Top explorers", "outline") + " " + button(realmURL+":explorers#hall-of-records", "Hall of records", "outline") + "\n\n"

	out += "## Your cockpit\n\n"
	out += "Your ship, its fuel and the stars in reach. Enter your address or @username:\n\n" + cockpitForm() + "\n"

	out += "## Why on a blockchain?\n\n"
	out += "**Exploring is free: you only pay to make history.** Looking around costs nothing and needs no wallet. "
	out += "A claim, a star's name or a postcard costs a small gas fee, because each becomes a public record that **nobody can change, "
	out += "not even Yonder's maker**: Yonder has no admin and no off switch, and its code can never be edited once deployed.\n\n"
	out += button(realmURL+":guide#why-on-a-blockchain", "Why it is worth it", "outline") + "\n\n"

	out += "## Built on Yonder\n\n"
	out += "The universe is open for other apps to build on. [Yonder Post](" + postURL + ") is the first: a separate realm "
	out += "that sends postcards from any star to a friend's wallet, each one noting who discovered the star.\n\n"
	out += button(postURL, "Open Yonder Post", "outline") + "\n\n"
	out += "<gno-details summary=\"How does a galaxy of 640 billion stars fit on a blockchain?\">\n\n"
	out += "Each cell of the galaxy has a fingerprint: a hash of its coordinates. That fingerprint decides, "
	out += "the same way on every computer, whether a star is there, its class, and its planets. "
	out += "Brightness follows the mass-luminosity relation, years follow Kepler's third law, and habitable "
	out += "zones follow the star's light, all in integer maths so every node agrees exactly. "
	out += "The universe takes zero bytes: about 640 billion star systems, none of them stored, and the chain is the clock: planets move one day per block.\n\n"
	out += "</gno-details>\n"
	return out
}

// todayCard is the day's two goals: the star of the day and the bounty.
func todayCard(height int64, today cosmos.System) string {
	next := (dayOf(height) + 1) * blocksPerDay
	link := "[" + today.Name + "](" + systemURL(today.X, today.Y) + ")"
	out := "## Today\n\n"
	d := discoveryAt(today.X, today.Y)
	if d != nil {
		out += "> [!NOTE]\n> **⭐ Star of the day: " + link + "**, " + today.Star.Spectral() + " " + today.Star.Kind() + " · claimed by " + explorerLink(d.By) + ". A new one comes " + inAbout(next-height) + ".\n"
	} else {
		pts, _ := worth(today, height)
		out += "> [!TIP]\n> **⭐ Star of the day: " + link + "**, " + today.Star.Spectral() + " " + today.Star.Kind() + " · **unclaimed**, worth " + itoa(pts) + " points and the *Star of the day* badge.\n"
	}
	out += ">\n> **🎯 Today's bounty:** " + bountyTexts[bountyOf(dayOf(height))] + ". Any star that matches scores **double**. A new bounty comes " + inAbout(next-height) + ".\n\n"
	out += button(systemURL(today.X, today.Y), "Visit "+today.Name, "")
	if d == nil {
		out += " " + button(claimURL(today.X, today.Y), "Fly there and claim", "outline")
	}
	return out + "\n\n"
}

// featured picks the star of the day: the brightest star in an 8 x 8 patch
// around a point that depends only on the day number.
func featured(day int64) (int64, int64) {
	x, y := featuredPatch(day)
	if p, ok := brightestNear(x, y, featuredSpan); ok {
		return p.X, p.Y
	}
	return 22, -51 // Biyys, should that patch ever be empty
}

// featuredSpan is the side of the patch of sky a day's star is picked from,
// and reserveDays how far ahead those stars are kept for their day.
const (
	featuredSpan = 8
	reserveDays  = 30
)

// featuredPatch is the centre of the patch the day's star comes from.
func featuredPatch(day int64) (int64, int64) {
	x := int64(cosmos.Noise(day, 0, 7)%2_000_001) - cosmos.MaxCoord
	y := int64(cosmos.Noise(day, 1, 7)%2_000_001) - cosmos.MaxCoord
	return x, y
}

// reservedFor reports the coming day whose star of the day is (x, y). The
// stars of the day follow from the code, so without this anyone could work
// them out and claim them early, and nobody could race for them on the day.
// Only a star inside a day's patch needs that patch scanned, so the check
// costs little.
func reservedFor(x, y, today int64) (int64, bool) {
	for day := today + 1; day <= today+reserveDays; day++ {
		cx, cy := featuredPatch(day)
		if x < cx-featuredSpan/2 || x >= cx+featuredSpan/2 || y < cy-featuredSpan/2 || y >= cy+featuredSpan/2 {
			continue
		}
		if fx, fy := featured(day); fx == x && fy == y {
			return day, true
		}
	}
	return 0, false
}

// brightestNear returns the hottest star in a size x size patch centred on
// (x, y); the first one found wins a tie.
func brightestNear(x, y, size int64) (cosmos.StarPoint, bool) {
	stars := cosmos.AreaStars(x-size/2, y-size/2, size, size)
	if len(stars) == 0 {
		return cosmos.StarPoint{}, false
	}
	best := stars[0]
	for _, p := range stars[1:] {
		if p.Class < best.Class {
			best = p
		}
	}
	return best, true
}

// renderWarp jumps to the brightest star near a random point. The point comes
// from the block height and n, so it changes every block, and "Warp again"
// (n+1) changes it within a block too. It is not a secret: anyone can work
// out where a warp lands, which is fine for sightseeing.
func renderWarp(height, n int64) string {
	x := int64(cosmos.Noise(height, n, 8)%2_000_001) - cosmos.MaxCoord
	y := int64(cosmos.Noise(height, n, 9)%2_000_001) - cosmos.MaxCoord
	p, ok := brightestNear(x, y, 6)
	if !ok {
		return renderEmpty(x, y)
	}
	ws, _ := cosmos.SystemAt(p.X, p.Y)
	intro := render.Image("Hyperspace jump: star streaks, a flash, and arrival at "+ws.Name, render.WarpSVG(ws.Name, ws.Star.Class, height+n)) + "\n\n"
	intro += "> [!INFO]\n> **Warp complete.** Your drive locked onto the brightest star in reach. "
	intro += "[Link to this system](" + systemURL(p.X, p.Y) + ")\n\n"
	intro += button(realmURL+":warp?n="+itoa(n+1), "Warp again", "") + "\n\n"
	return renderSystem(p.X, p.Y, height, 1, false, intro)
}

// claimsIn returns the claims in the GalaxySpan x GalaxySpan sectors around
// sector (csx, csy): each sector's claims sit together in discoveries.
func claimsIn(csx, csy int64) []*Discovery {
	var out []*Discovery
	half := render.GalaxySpan / 2
	for sy := csy - half; sy <= csy+half; sy++ {
		for sx := csx - half; sx <= csx+half; sx++ {
			k := coordKey(sx, sy)
			discoveries.Iterate(k+"/", k+"0", func(_ string, v any) bool {
				out = append(out, v.(*Discovery))
				return false
			})
		}
	}
	return out
}

// trailMax is how many of an explorer's newest claims a map draws as a flight
// path. Ordering a thousand claims one by one would cost more gas than a page
// may use, and a longer trail is only a tangle.
const trailMax = 40

// addToTrail adds a claim to a flight path kept oldest first, holding only the
// newest trailMax claims.
func addToTrail(t []*Discovery, d *Discovery) []*Discovery {
	if len(t) == trailMax {
		if d.Height <= t[0].Height {
			return t
		}
		t = t[1:]
	}
	t = append(t, d)
	for i := len(t) - 1; i > 0 && t[i-1].Height > t[i].Height; i-- {
		t[i], t[i-1] = t[i-1], t[i]
	}
	return t
}

func renderGalaxy(csx, csy int64, query string, height int64) string {
	stars := render.GalaxyStars(csx, csy)
	half := render.GalaxySpan / 2
	inView := func(x, y int64) bool {
		sx, sy := cosmos.SectorOf(x, y)
		return sx >= csx-half && sx <= csx+half && sy >= csy-half && sy <= csy+half
	}
	var o render.GalaxyOverlay

	// Claims, and the explorers with the most of them here, who get colours.
	claims := claimsIn(csx, csy)
	counts := map[address]int{}
	var owners []address
	for _, d := range claims {
		if counts[d.By] == 0 {
			owners = append(owners, d.By)
		}
		counts[d.By]++
	}
	for i := 1; i < len(owners); i++ { // most claims first; ties keep first-seen order
		for j := i; j > 0 && counts[owners[j]] > counts[owners[j-1]]; j-- {
			owners[j], owners[j-1] = owners[j-1], owners[j]
		}
	}
	color := map[address]int{}
	for i, a := range owners {
		if i < len(render.ExplorerColors) {
			color[a] = i
			o.Owners = append(o.Owners, who(a))
		}
	}
	side := map[address]int{} // each owner's fleet, looked up once
	for _, a := range owners {
		if e := explorerOf(a); e != nil {
			side[a] = e.Fleet
		}
	}
	trails := map[address][]*Discovery{}
	for _, d := range claims {
		owner, ok := color[d.By]
		if !ok {
			owner = -1
		}
		o.Claims = append(o.Claims, render.Claim{X: d.X, Y: d.Y, Owner: owner, Fleet: side[d.By]})
		if ok {
			trails[d.By] = addToTrail(trails[d.By], d)
		}
	}
	for a, t := range trails {
		tr := render.Trail{Owner: color[a]}
		for _, d := range t {
			tr.Points = append(tr.Points, cosmos.Coord{d.X, d.Y})
		}
		o.Trails = append(o.Trails, tr)
	}

	// The viewer, when the map was opened from a cockpit (?who=).
	var viewer *Explorer
	whoQ := queryValue(query, "who")
	if a, ok := lookupExplorer(whoQ); ok && whoQ != "" {
		viewer = explorerOf(a)
	}

	// Landmarks: the bright stars, by name.
	landmarks := ""
	for _, p := range stars {
		if p.Class > cosmos.ClassA {
			continue
		}
		s, _ := cosmos.SystemAt(p.X, p.Y)
		o.Names = append(o.Names, render.Blip{p.X, p.Y, s.Name})
		landmarks += "- [" + s.Name + "](" + systemURL(p.X, p.Y) + ") " + s.Star.Spectral() + " · "
		if d := discoveryAt(p.X, p.Y); d != nil {
			landmarks += "claimed by " + explorerLink(d.By) + "\n"
			continue
		}
		landmarks += "**unclaimed**"
		if viewer != nil {
			landmarks += " · " + itoa(fuelCost(cosmos.Distance(viewer.ShipX, viewer.ShipY, p.X, p.Y))) + " fuel from your ship"
		}
		landmarks += "\n"
	}

	fx, fy := featured(dayOf(height))
	if inView(fx, fy) {
		today, _ := cosmos.SystemAt(fx, fy)
		o.Today, o.HasToday = render.Blip{fx, fy, today.Name}, true
	}

	// The viewer's ship.
	shipNote := ""
	keep := "" // carries ?who= on to the next map
	if a, ok := lookupExplorer(whoQ); ok && whoQ != "" {
		keep = "?who=" + a.String()
		if e := explorerOf(a); e != nil {
			ship, _ := cosmos.SystemAt(e.ShipX, e.ShipY)
			fuel, tank := fuelAt(e, height), tankOf(e)
			ssx, ssy := cosmos.SectorOf(e.ShipX, e.ShipY)
			if inView(e.ShipX, e.ShipY) {
				o.Ship, o.HasShip = render.Blip{e.ShipX, e.ShipY, ship.Name}, true
				o.Reach, o.Range, o.FuelStep = fuel*cellsPerFuel, tank*cellsPerFuel, cellsPerFuel
				shipNote = "**Your ship** is the green arrow at " + ship.Name + ", with " + itoa(fuel) + " of " + itoa(tank) + " fuel. Each green ring is one more fuel: a star inside the first ring costs 1 to fly to, inside the second 2, and so on. "
			} else {
				shipNote = "Your ship is at " + ship.Name + ", in sector " + itoa(ssx) + ", " + itoa(ssy) + ", off this map. "
			}
			shipNote += button(realmURL+":galaxy/"+itoa(ssx)+"/"+itoa(ssy)+keep, "Centre on my ship", "outline") + " " + button(cockpitURL(a), "Cockpit", "outline") + "\n\n"
		}
	}

	out := "# Galaxy map\n\n"
	if csx == 0 && csy == 0 {
		out += "> [!TIP]\n> **The home sectors: new pilots start here.** To claim your first star, open a landmark below or pick a sector, then press **Fly here and claim**.\n\n"
	}
	out += strconv.Itoa(len(stars)) + " stars in the 25 sectors around sector " + itoa(csx) + ", " + itoa(csy) + " (outlined in green). "
	out += plural(len(claims), "star") + " claimed here, by " + plural(len(owners), "explorer") + ".\n\n"
	out += render.Image("Galaxy map around sector "+itoa(csx)+", "+itoa(csy)+": "+strconv.Itoa(len(stars))+" stars, "+strconv.Itoa(len(claims))+" claimed", render.GalaxySVG(csx, csy, stars, o)) + "\n\n"
	if shipNote != "" {
		out += shipNote
	} else {
		out += "*Rings are claimed stars, in their explorer's colour, and dashed lines the order they claimed them in (the latest " + itoa(trailMax) + " each). A glow behind a ring shows its pilot's fleet. Open the map from your [cockpit](" + realmURL + ":cockpit) to see your ship and how far your fuel reaches.*\n\n"
	}

	pan := func(dx, dy int64, label string) string {
		return button(realmURL+":galaxy/"+itoa(csx+dx*render.GalaxySpan)+"/"+itoa(csy+dy*render.GalaxySpan)+keep, label, "outline")
	}
	out += "**Move the map:** " + pan(-1, 0, "← West") + " " + pan(0, 1, "↑ North") + " " + pan(0, -1, "↓ South") + " " + pan(1, 0, "East →") + "\n\n"

	out += "## Landmarks\n\nThe bright stars on this map. Open one to see what it is worth.\n\n"
	if o.HasToday {
		out += "- ★ [" + o.Today.Name + "](" + systemURL(fx, fy) + "): **today's star of the day**, the gold target on the map\n"
	}
	if landmarks == "" && !o.HasToday {
		out += "*No bright stars here: only yellow, orange and red ones. Pan the map to find a blue glow.*\n\n"
	} else {
		out += landmarks + "\n"
	}
	if len(owners) > 0 {
		out += "## Explorers here\n\nIn the colours of the map's legend, most claims first.\n\n"
		for i, a := range owners {
			if i == 8 {
				out += "- and " + plural(len(owners)-8, "more explorer") + "\n"
				break
			}
			out += "- " + explorerLink(a) + ": " + plural(counts[a], "star") + "\n"
		}
		out += "\n"
	}

	// Per-sector counts, whether a sector holds a bright (O, B or A) star,
	// and how many of its stars are claimed.
	var count, claimed [render.GalaxySpan][render.GalaxySpan]int
	var bright [render.GalaxySpan][render.GalaxySpan]bool
	for _, p := range stars {
		sx, sy := cosmos.SectorOf(p.X, p.Y)
		c, r := sx-csx+half, csy+half-sy // column from the west, row from the north
		count[r][c]++
		if p.Class <= cosmos.ClassA {
			bright[r][c] = true
		}
	}
	for _, d := range claims {
		sx, sy := cosmos.SectorOf(d.X, d.Y)
		claimed[csy+half-sy][sx-csx+half]++
	}
	out += "## Pick a sector\n\nStars per sector, laid out like the map. **Bold** counts hold a rare bright star; ⚑ counts the claimed ones.\n\n"
	out += "| |"
	for c := int64(0); c < render.GalaxySpan; c++ {
		out += " " + itoa(csx-half+c) + " |"
	}
	out += "\n|---|"
	for c := int64(0); c < render.GalaxySpan; c++ {
		out += "---|"
	}
	out += "\n"
	for r := int64(0); r < render.GalaxySpan; r++ {
		sy := csy + half - r
		out += "| **" + itoa(sy) + "** |"
		for c := int64(0); c < render.GalaxySpan; c++ {
			sx := csx - half + c
			label := strconv.Itoa(count[r][c])
			if bright[r][c] {
				label = "**" + label + "**"
			}
			if claimed[r][c] > 0 {
				label += " ⚑" + strconv.Itoa(claimed[r][c])
			}
			out += " [" + label + "](" + realmURL + ":sector/" + itoa(sx) + "/" + itoa(sy) + ") |"
		}
		out += "\n"
	}
	out += "\n*Columns are sector x (west to east), rows are sector y (north at the top). The galaxy runs from sector -62500 to 62499 each way.*\n\n"
	return out + "### Go to coordinates\n\n" + jumpForm()
}

func jumpForm() string {
	return "<gno-form path=\"jump\">\n" +
		"<gno-input name=\"x\" type=\"number\" placeholder=\"x: east–west, -1000000 to 1000000\" />\n" +
		"<gno-input name=\"y\" type=\"number\" placeholder=\"y: south–north, -1000000 to 1000000\" />\n" +
		"</gno-form>\n"
}

func renderSector(sx, sy int64) string {
	systems := render.SectorSystems(sx, sy)
	out := "# Sector " + itoa(sx) + ", " + itoa(sy) + "\n\n"
	out += strconv.Itoa(len(systems)) + " star systems. A green ring marks a habitable world.\n\n"
	out += render.Image("Star map of sector "+itoa(sx)+", "+itoa(sy), render.SectorSVG(sx, sy, systems)) + "\n\n"

	sectorLink := func(dx, dy int64, label string) string {
		return button(realmURL+":sector/"+itoa(sx+dx)+"/"+itoa(sy+dy), label, "outline")
	}
	out += "<gno-columns>\n" + sectorLink(-1, 0, "← West") + "\n"
	out += "<gno-columns-sep>\n" + sectorLink(0, 1, "↑ North") + "\n" + sectorLink(0, -1, "↓ South") + "\n"
	out += "<gno-columns-sep>\n" + sectorLink(1, 0, "East →") + "\n</gno-columns>\n\n"

	k := bountyOf(dayOf(runtime.ChainHeight()))
	out += "| System | Star | Worlds | Habitable world | Today's bounty | Discovered by |\n|---|---|---|---|---|---|\n"
	for _, s := range systems {
		mark, bounty, by := "", "", ""
		if hasHabitable(s) {
			mark = "yes"
		}
		if bountyMatch(k, s) {
			bounty = "**match**"
		}
		if d := discoveryAt(s.X, s.Y); d != nil {
			by = explorerLink(d.By)
		}
		out += "| [" + s.Name + "](" + systemURL(s.X, s.Y) + ") | " + s.Star.Spectral() + " " + s.Star.Kind() + " | " + strconv.Itoa(len(s.Planets)) + " | " + mark + " | " + bounty + " | " + by + " |\n"
	}
	return out + "\nToday's bounty is " + bountyTexts[k] + ": claim a match for double points.\n"
}

// renderSystem draws system (x, y) at block height. speed > 1 is a
// time-lapse; classic picks the flat top-down picture instead of the scene;
// intro, if any, goes under the header (the warp uses it).
func renderSystem(x, y, height, speed int64, classic bool, intro string) string {
	s, _ := cosmos.SystemAt(x, y)
	sx, sy := cosmos.SectorOf(x, y)
	st := s.Star

	out := "# " + s.Name + "\n\n"
	if nick := StarNickname(x, y); nick != "" {
		out += "*Named* ***" + nick + "*** *by its discoverer*\n\n"
	}
	out += "**" + st.Spectral() + " " + st.Kind() + "** at (" + itoa(x) + ", " + itoa(y) + ") in [sector " + itoa(sx) + ", " + itoa(sy) + "](" + realmURL + ":sector/" + itoa(sx) + "/" + itoa(sy) + ")\n\n"
	out += intro
	alt := s.Name + ", " + st.Kind() + " with " + worlds(len(s.Planets)) + ", at block " + itoa(height)
	if classic {
		out += render.Image(alt, render.SystemSVG(s, height, speed)) + "\n\n"
	} else {
		out += render.Image(alt, render.SystemScene(s, height, speed)) + "\n\n"
	}
	if len(s.Planets) > 0 {
		out += speedButton(x, y, 1, speed, "Real time") + " " + speedButton(x, y, 20, speed, "Time-lapse ×20") + " " + speedButton(x, y, 200, speed, "Time-lapse ×200")
		if classic {
			out += " " + button(systemURL(x, y), "3D view", "outline")
		} else {
			out += " " + button(systemURL(x, y)+"?view=classic", "Top-down view", "outline")
		}
		out += "\n\n"
	}

	out += "> *Captain's log, block " + itoa(height) + ":* " + logLine(s) + "\n\n"
	out += discoveryBlock(s, height)
	if st.Class <= cosmos.ClassB {
		out += "> [!NOTE]\n> A rare " + st.Kind() + ": fewer than 1 star in 700 is this hot.\n\n"
	}
	for _, p := range s.Planets {
		if p.Habitable() {
			out += "> [!TIP]\n> **" + s.Name + " " + p.Letter + "** is a habitable " + p.Type.String() + ", " + fixed(p.RadiusCE, 2) + " times the size of Earth.\n\n"
		}
	}

	out += "## The star\n\n" + render.Image("Facts about "+s.Name+": size, temperature, habitable zone", render.StarCard(s)) + "\n\n"
	out += "<gno-details summary=\"All star data\">\n\n"
	out += "| Star | |\n|---|---|\n"
	out += "| Surface | " + itoa(st.TempK) + " K |\n"
	out += "| Mass | " + fixed(st.MassMS, 3) + " suns |\n"
	out += "| Light | " + fixed(st.LumMS, 3) + " suns |\n"
	out += "| Radius | " + fixed(st.RadiusMS, 3) + " suns |\n"
	out += "| Habitable zone | " + fixed(s.HZInnerMAU, 3) + "–" + fixed(s.HZOuterMAU, 3) + " AU |\n"
	out += "| Frost line | " + fixed(s.FrostMAU, 3) + " AU |\n\n</gno-details>\n\n"

	if len(s.Planets) == 0 {
		out += "*No planets formed here.*\n\n"
	} else {
		out += "## Worlds\n\n" + render.Image("The worlds of "+s.Name, render.PlanetStrip(s)) + "\n\n"
		if a, ok := render.AsteroidBelt(s); ok {
			out += "An **asteroid belt** circles at " + fixed(a, 3) + " AU, in the widest gap between orbits.\n\n"
		}
		if render.HasComet(s) {
			out += "A **comet** swings through on a long, stretched orbit, crawling far out and whipping past the star.\n\n"
		}
		out += "<gno-details summary=\"All planet data\">\n\n"
		out += "| | World | Orbit | Year | Size | |\n|---|---|---|---|---|---|\n"
		for _, p := range s.Planets {
			out += "| " + p.Letter + " | " + p.Type.String() + " | " + fixed(p.OrbitMAU, 3) + " AU | " + fixed(p.PeriodMDays/10, 2) + " days | " + fixed(p.RadiusCE, 2) + " Earths | " + planetNotes(p) + " |\n"
		}
		out += "\n</gno-details>\n"
		if speed == 1 {
			out += "\n*Planets move one day per block; the picture glides at the chain's pace. Reload to re-sync.*\n\n"
		} else {
			out += "\n*Time-lapse: " + itoa(speed) + " times the chain's pace, with the fastest worlds slowed to stay visible. Planets start where the chain says they are now.*\n\n"
		}
	}

	out += "## Nearby stars\n\n"
	for _, c := range nearest(x, y, 6, 6) {
		ns, _ := cosmos.SystemAt(c.X, c.Y)
		out += "- [" + ns.Name + "](" + systemURL(c.X, c.Y) + "): " + ns.Star.Spectral() + " " + ns.Star.Kind() + ", " + cellsAway(cosmos.Distance(x, y, c.X, c.Y)) + "\n"
	}
	return out
}

func speedButton(x, y, speed, current int64, label string) string {
	href := systemURL(x, y)
	if speed > 1 {
		href += "?speed=" + itoa(speed)
	}
	if speed == current {
		return button(href, label, "")
	}
	return button(href, label, "outline")
}

// parseSpeed accepts the time-lapse speeds the buttons offer; anything else
// means real time.
func parseSpeed(s string) int64 {
	switch s {
	case "20":
		return 20
	case "200":
		return 200
	}
	return 1
}

func worlds(n int) string {
	switch n {
	case 0:
		return "no planets"
	case 1:
		return "one planet"
	}
	return strconv.Itoa(n) + " planets"
}

func renderEmpty(x, y int64) string {
	out := "# Empty space\n\nNo star at (" + itoa(x) + ", " + itoa(y) + "). Only dust and silence, but your scanner picks up stars nearby.\n\n"
	list := ""
	var blips []render.Blip
	for _, c := range nearest(x, y, render.RadarRange, 4) {
		ns, _ := cosmos.SystemAt(c.X, c.Y)
		blips = append(blips, render.Blip{c.X, c.Y, ns.Name})
		list += "- [" + ns.Name + "](" + systemURL(c.X, c.Y) + "): " + ns.Star.Spectral() + ", " + cellsAway(cosmos.Distance(x, y, c.X, c.Y)) + "\n"
	}
	r := int64(render.RadarRange)
	stars := cosmos.AreaStars(x-r, y-r, 2*r+1, 2*r+1)
	out += render.Image("Radar around ("+itoa(x)+", "+itoa(y)+") showing "+strconv.Itoa(len(stars))+" stars within "+itoa(r)+" cells", render.RadarSVG(x, y, stars, blips)) + "\n\n"
	return out + "## Nearest stars\n\n" + list + "\n" + jumpForm()
}

// nearest returns up to `limit` systems within `radius` cells of (x, y),
// closest first, excluding (x, y) itself.
func nearest(x, y, radius int64, limit int) []cosmos.Coord {
	type cand struct {
		c  cosmos.Coord
		d2 int64
	}
	var found []cand
	for dy := -radius; dy <= radius; dy++ {
		for dx := -radius; dx <= radius; dx++ {
			if (dx == 0 && dy == 0) || !cosmos.Exists(x+dx, y+dy) {
				continue
			}
			c := cand{cosmos.Coord{x + dx, y + dy}, dx*dx + dy*dy}
			// insertion keeps the list sorted and short
			i := len(found)
			found = append(found, c)
			for i > 0 && found[i-1].d2 > c.d2 {
				found[i] = found[i-1]
				i--
			}
			found[i] = c
			if len(found) > limit {
				found = found[:limit]
			}
		}
	}
	out := make([]cosmos.Coord, len(found))
	for i, f := range found {
		out[i] = f.c
	}
	return out
}

func planetNotes(p cosmos.Planet) string {
	var notes []string
	if p.Habitable() {
		notes = append(notes, "habitable")
	}
	if p.Rings {
		notes = append(notes, "rings")
	}
	switch {
	case p.Moons == 1:
		notes = append(notes, "1 moon")
	case p.Moons > 1:
		notes = append(notes, itoa(p.Moons)+" moons")
	}
	return strings.Join(notes, ", ")
}

func cellsAway(d int64) string { return cells(d) + " away" }

// cells writes a distance: "1 cell", "948,216 cells".
func cells(d int64) string {
	if d == 1 {
		return "1 cell"
	}
	return grouped(d) + " cells"
}

// grouped writes a number with thousands separators: 1234567 -> "1,234,567".
func grouped(v int64) string {
	s := itoa(v)
	neg := v < 0
	if neg {
		s = s[1:]
	}
	out := ""
	for len(s) > 3 {
		out = "," + s[len(s)-3:] + out
		s = s[:len(s)-3]
	}
	if neg {
		return "-" + s + out
	}
	return s + out
}

// classLetters are the spectral class letters, hottest first.
const classLetters = "OBAFGKM"

var starWords = [7]string{
	"a blazing blue giant", "a brilliant blue-white star", "a white star", "a pale yellow-white star",
	"a sun much like our own", "a warm orange dwarf", "a dim red dwarf",
}

// logLine is a one-line impression of a system, written from its facts:
// what kind of sun it is, how many worlds, and up to two highlights.
func logLine(s cosmos.System) string {
	out := "You arrive at " + s.Name + ", " + starWords[s.Star.Class]
	if len(s.Planets) == 0 {
		return out + ", alone in its dust. No worlds formed here."
	}
	out += " with " + worlds(len(s.Planets)) + "."
	var notes []string
	for _, p := range s.Planets {
		if p.Habitable() {
			if p.Type == cosmos.Terran {
				notes = append(notes, s.Name+" "+p.Letter+" has continents and seas")
			} else {
				notes = append(notes, s.Name+" "+p.Letter+" is wrapped in a single ocean")
			}
			break
		}
	}
	if render.HasComet(s) {
		notes = append(notes, "a comet is falling towards the star")
	}
	for _, p := range s.Planets {
		if p.Rings {
			notes = append(notes, "world "+p.Letter+" wears rings")
			break
		}
	}
	if _, ok := render.AsteroidBelt(s); ok {
		notes = append(notes, "a belt of rocks glitters between the orbits")
	}
	if p := s.Planets[len(s.Planets)-1]; p.Type == cosmos.GasGiant {
		notes = append(notes, "a gas giant guards the outer dark")
	}
	switch {
	case len(notes) == 1:
		out += " " + capitalise(notes[0]) + "."
	case len(notes) >= 2:
		out += " " + capitalise(notes[0]) + ", and " + notes[1] + "."
	}
	return out
}

func capitalise(s string) string {
	if s == "" || s[0] < 'a' || s[0] > 'z' {
		return s
	}
	return string(s[0]-32) + s[1:]
}

func hasHabitable(s cosmos.System) bool {
	for _, p := range s.Planets {
		if p.Habitable() {
			return true
		}
	}
	return false
}

func systemURL(x, y int64) string { return realmURL + ":system/" + itoa(x) + "/" + itoa(y) }

func button(href, label, variant string) string {
	if variant == "" {
		return "<gno-button href=\"" + href + "\" label=\"" + label + "\" />"
	}
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\" variant=\"" + variant + "\" />"
}

// queryValue returns the value of key in a URL query like "x=1&y=2".
func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		k, v, _ := strings.Cut(kv, "=")
		if k == key {
			return v
		}
	}
	return ""
}

func parseCoord(s string) (int64, bool) {
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil || v < -cosmos.MaxCoord || v > cosmos.MaxCoord {
		return 0, false
	}
	return v, true
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }

// plain keeps only harmless characters of something a visitor typed, so a
// page can show it back. Without this, a crafted link could add its own
// headings, links or forms to a page that looks like ours.
func plain(s string) string {
	out := ""
	for i := 0; i < len(s) && len(out) < 60; i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("/_-.,@=?& ", c) >= 0 {
			out += s[i : i+1]
		}
	}
	if out == "" {
		return "?"
	}
	return out
}

// fixed formats v / 10^digits with that many decimals: fixed(1234, 3) = "1.234".
func fixed(v int64, digits int) string {
	neg := v < 0
	if neg {
		v = -v
	}
	pow := int64(1)
	for i := 0; i < digits; i++ {
		pow *= 10
	}
	frac := strconv.FormatInt(v%pow, 10)
	for len(frac) < digits {
		frac = "0" + frac
	}
	out := strconv.FormatInt(v/pow, 10) + "." + frac
	if neg {
		out = "-" + out
	}
	return out
}
