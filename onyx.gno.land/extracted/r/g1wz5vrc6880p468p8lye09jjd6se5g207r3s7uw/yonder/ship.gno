package yonder

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
	users "gno.land/r/sys/users"
)

// Every explorer flies a ship. The first discovery lands it, anywhere, with
// a full tank. After that the ship sits at the latest star it claimed, and
// flying to the next one costs fuel by distance, so where you are decides
// what you can reach. Fuel refills slowly. A hyperjump crosses the whole
// galaxy but takes a full tank, so racing to a far star of the day means
// giving up the claims that fuel would have bought nearby.

const (
	cellsPerFuel = 10  // a flight costs 1 fuel for every 10 cells, or part of 10
	fuelBlocks   = 100 // 1 fuel comes back every 100 blocks, about 6 minutes
	reachCells   = 20  // the cockpit lists stars this close to the ship
)

// tankSizes is how much fuel the tank holds at each rank.
var tankSizes = [len(rankNames)]int64{10, 12, 15, 20, 25}

func tankOf(e *Explorer) int64 { return tankSizes[rankOf(e.Points)] }

// fuelCost is what flying d cells costs: nothing to stay put.
func fuelCost(d int64) int64 { return (d + cellsPerFuel - 1) / cellsPerFuel }

// fuelAt is e's fuel at height, refilled since it was last counted.
func fuelAt(e *Explorer, height int64) int64 {
	f := e.Fuel + (height-e.FuelAt)/fuelBlocks
	if t := tankOf(e); f > t {
		return t
	}
	return f
}

// spendFuel counts e's fuel at height and takes cost from it. Part of a
// refill already under way is kept, unless the tank was full.
func spendFuel(e *Explorer, height, cost int64) {
	gained := (height - e.FuelAt) / fuelBlocks
	if e.Fuel+gained >= tankOf(e) {
		e.Fuel, e.FuelAt = tankOf(e), height
	} else {
		e.Fuel += gained
		e.FuelAt += gained * fuelBlocks
	}
	e.Fuel -= cost
}

// refillIn is how many blocks until e gains its next fuel and until its
// tank is full; both are 0 when it is full.
func refillIn(e *Explorer, height int64) (next, full int64) {
	missing := tankOf(e) - fuelAt(e, height)
	if missing <= 0 {
		return 0, 0
	}
	next = fuelBlocks - (height-e.FuelAt)%fuelBlocks
	return next, next + (missing-1)*fuelBlocks
}

// flightCost is the fuel e needs to fly to (x, y), checked against what is
// in the tank; a flight the tank cannot pay for is refused with a way out.
func flightCost(e *Explorer, x, y, height int64, name string) int64 {
	d := cosmos.Distance(e.ShipX, e.ShipY, x, y)
	cost, have := fuelCost(d), fuelAt(e, height)
	if cost > have {
		msg := name + " is " + cellsAway(d) + " from your ship and the flight needs " + itoa(cost) + " fuel, but you have " + itoa(have)
		if tank := tankOf(e); cost > tank {
			panic(msg + ", and your tank holds " + itoa(tank) + ": hyperjump near it first (a full tank), or claim a star closer to your ship")
		}
		next, _ := refillIn(e, height)
		panic(msg + ". 1 fuel comes back " + inAbout(next) + "; or claim a star closer to your ship")
	}
	return cost
}

// Jump hyperjumps the caller's ship to the star at (x, y), anywhere in the
// galaxy. It takes a full tank and empties it; claiming the star the ship
// lands on then costs no fuel, though somebody may claim it first.
func Jump(cur realm, x, y int64) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("ships are flown by people: call Jump from your wallet")
	}
	s, ok := cosmos.SystemAt(x, y)
	if !ok {
		panic("there is no star at (" + itoa(x) + ", " + itoa(y) + "): a hyperjump must lock onto a star")
	}
	e := explorerOf(prev.Address())
	if e == nil {
		panic("you have no ship yet: your first discovery takes no fuel, can be anywhere, and lands your ship there")
	}
	if e.ShipX == x && e.ShipY == y {
		panic("your ship is already at " + s.Name)
	}
	height := runtime.ChainHeight()
	tank, have := tankOf(e), fuelAt(e, height)
	if have < tank {
		_, full := refillIn(e, height)
		panic("a hyperjump takes a full tank: you have " + itoa(have) + " of " + itoa(tank) + " fuel, full " + inAbout(full))
	}
	spendFuel(e, height, tank)
	e.ShipX, e.ShipY = x, y
	chain.Emit("Jump", "x", itoa(x), "y", itoa(y), "name", s.Name, "by", e.Addr.String())
}

// Ship tells where an explorer's ship is parked and how much fuel it has
// now, so other realms can build on it. ok is false for an address that
// has not discovered a star yet.
func Ship(a address) (x, y, fuel, tank int64, ok bool) {
	e := explorerOf(a)
	if e == nil {
		return 0, 0, 0, 0, false
	}
	return e.ShipX, e.ShipY, fuelAt(e, runtime.ChainHeight()), tankOf(e), true
}

func jumpURL(x, y int64) string {
	return realmURL + "$help&func=Jump&x=" + itoa(x) + "&y=" + itoa(y)
}

func cockpitURL(a address) string { return realmURL + ":cockpit/" + a.String() }

// ---- The cockpit ----

// cockpitForm asks for an address or username: a page cannot know who is
// looking at it, so the cockpit is opened by name and then bookmarked.
func cockpitForm() string {
	return "<gno-form path=\"cockpit\">\n" +
		"<gno-input name=\"who\" placeholder=\"your address (g1…) or @username\" />\n" +
		"</gno-form>\n"
}

// lookupExplorer reads an address or a username, with or without its @
// (a form sends @ as %40).
func lookupExplorer(s string) (address, bool) {
	s = strings.TrimSpace(strings.ReplaceAll(s, "+", " "))
	s = strings.TrimPrefix(strings.TrimPrefix(s, "%40"), "@")
	if a := address(s); a.IsValid() {
		return a, true
	}
	if s == "" {
		return "", false
	}
	if u, _ := users.ResolveName(s); u != nil {
		return u.Addr(), true
	}
	return "", false
}

// reachable is one star the cockpit's scanner shows.
type reachable struct {
	s cosmos.System
	d int64
}

// classDots mark star classes in the scanner, hottest first.
var classDots = [7]string{"🔵", "🔵", "⚪", "⚪", "🟡", "🟠", "🔴"}

// inReach returns up to show unclaimed stars within reachCells of (x, y),
// as a scanner sees them: the hottest (rarest) first, then the nearest. It
// looks up claims only for stars that would make the list, and builds in
// full only the ones it returns.
func inReach(x, y int64, show int) []reachable {
	type pt struct {
		p  cosmos.StarPoint
		d2 int64
	}
	before := func(a, b pt) bool { return a.p.Class < b.p.Class || a.p.Class == b.p.Class && a.d2 < b.d2 }
	var list []pt
	r := int64(reachCells)
	for _, p := range cosmos.AreaStars(x-r, y-r, 2*r+1, 2*r+1) {
		dx, dy := p.X-x, p.Y-y
		c := pt{p, dx*dx + dy*dy}
		if c.d2 > r*r || len(list) == show && !before(c, list[show-1]) || discoveryAt(p.X, p.Y) != nil {
			continue
		}
		if len(list) < show {
			list = append(list, pt{})
		}
		i := len(list) - 1
		for i > 0 && before(c, list[i-1]) {
			list[i] = list[i-1]
			i--
		}
		list[i] = c
	}
	out := make([]reachable, 0, len(list))
	for _, c := range list {
		sys, _ := cosmos.SystemAt(c.p.X, c.p.Y)
		out = append(out, reachable{sys, cosmos.Distance(x, y, c.p.X, c.p.Y)})
	}
	return out
}

func renderCockpit(input string, height int64) string {
	out := "# Cockpit\n\n"
	if input == "" {
		out += "Your ship, your fuel and the stars in reach, all on one page. Enter your wallet address, or your gno.land username if you have one, then **bookmark the page**: "
		out += "a page cannot tell who is looking at it, so this is how it knows the ship is yours.\n\n"
		return out + cockpitForm() + "\nNo ship yet? Your first discovery can be anywhere and takes no ship fuel: [How to play](" + realmURL + ":guide).\n"
	}
	a, ok := lookupExplorer(input)
	if !ok {
		return out + "No wallet or username `" + plain(input) + "` found. Try your full address, which starts with g1.\n\n" + cockpitForm()
	}
	day := dayOf(height)
	fx, fy := featured(day)
	today, _ := cosmos.SystemAt(fx, fy)
	e := explorerOf(a)
	if e == nil {
		out = "# Cockpit · " + who(a) + "\n\n" + who(a) + " has no ship yet. **Your first discovery can be anywhere and takes no ship fuel**: it lands your ship there with a full tank of " + itoa(tankSizes[0]) + " fuel.\n\n"
		if discoveryAt(fx, fy) == nil {
			out += "A fine place to start is today's star of the day, " + today.Name + ": claiming it also earns a badge.\n\n"
			return out + button(startURL(), startLabel, "") + " " + button(claimURL(fx, fy), "Claim "+today.Name+", the star of the day", "outline") + " " + button(realmURL+":warp?n=1", "Warp to a random star", "outline") + " " + button(realmURL+":guide", "How to play", "outline") + "\n"
		}
		return out + button(startURL(), startLabel, "") + " " + button(realmURL+":warp?n=1", "Warp to a random star", "outline") + " " + button(realmURL+":guide", "How to play", "outline") + "\n"
	}

	ship, _ := cosmos.SystemAt(e.ShipX, e.ShipY)
	sx, sy := cosmos.SectorOf(e.ShipX, e.ShipY)
	fuel, tank := fuelAt(e, height), tankOf(e)
	next, full := refillIn(e, height)
	note := "Tank full: you can hyperjump anywhere"
	if fuel < tank {
		note = "+1 fuel " + inAbout(next) + " · full " + inAbout(full)
	}
	out = "# Cockpit\n\n**" + rankNames[rankOf(e.Points)] + " " + who(e.Addr) + "** · " + rankLine(e) + "\n\n"
	out += render.Image("Fuel "+itoa(fuel)+" of "+itoa(tank)+", parked at "+ship.Name+". "+note, render.FuelSVG(ship.Name, fuel, tank, note, e.ShipX^e.ShipY)) + "\n\n"
	out += "Parked at **[" + ship.Name + "](" + systemURL(e.ShipX, e.ShipY) + ")** (" + itoa(e.ShipX) + ", " + itoa(e.ShipY) + ") · " + plural(int(e.Count), "discovery") + "\n\n"
	out += streakLine(e, height) + "\n\n"
	out += cockpitFleet(e)
	out += button(realmURL+":galaxy/"+itoa(sx)+"/"+itoa(sy)+"?who="+e.Addr.String(), "Map around my ship", "outline") + " " + button(realmURL+":sector/"+itoa(sx)+"/"+itoa(sy), "My sector", "outline") + " " +
		button(realmURL+":explorer/"+e.Addr.String(), "My logbook", "outline") + "\n\n"

	out += "## Stars in reach\n\n"
	out += "Flying costs **1 fuel for every 10 cells**. Today's bounty is " + bountyTexts[bountyOf(day)] + ": a match scores double.\n\n"
	list := inReach(e.ShipX, e.ShipY, 8)
	if len(list) == 0 {
		out += "*Every star near your ship is claimed. Try the map, or hyperjump somewhere new.*\n\n"
	} else {
		out += "| Star and class | Trip | |\n|---|---|---|\n"
		for _, r := range list {
			cost := fuelCost(r.d)
			action := "[**Claim**](" + claimURL(r.s.X, r.s.Y) + ")"
			if cost > fuel {
				action = "*needs fuel*"
			}
			out += "| [" + r.s.Name + "](" + systemURL(r.s.X, r.s.Y) + ") " + classDots[r.s.Star.Class] + " " + r.s.Star.Spectral() + " | " + itoa(r.d) + " cells, " + itoa(cost) + " fuel | " + action + " |\n"
		}
		out += "\nYour scanner reads only class and distance, hottest first. Hot stars (🔵 O and B, ⚪ A and F) are rarer and worth more. "
		out += "Habitable worlds show on a star's page; whatever waits there, you only find when you land.\n\n"
	}

	out += "## Hyperjump\n\n"
	dToday := cosmos.Distance(e.ShipX, e.ShipY, fx, fy)
	todayLink := "[" + today.Name + "](" + systemURL(fx, fy) + ")"
	switch {
	case discoveryAt(fx, fy) != nil:
		out += "The star of the day, " + todayLink + ", is already claimed. "
	case fx == e.ShipX && fy == e.ShipY:
		out += "**You are parked at the star of the day, " + todayLink + ", and it is unclaimed: claim it now, for no fuel.**\n\n" + button(claimURL(fx, fy), "Claim "+today.Name, "") + "\n\n"
	default:
		out += "The star of the day, " + todayLink + ", is unclaimed and " + cellsAway(dToday) + ". "
	}
	if fuel == tank {
		out += "Your tank is full, so you can hyperjump to **any star in the galaxy**. It empties the tank, and claiming the star you land on costs no fuel.\n\n"
		if discoveryAt(fx, fy) == nil && (fx != e.ShipX || fy != e.ShipY) {
			out += button(jumpURL(fx, fy), "Hyperjump to "+today.Name, "") + " "
		}
		out += button(realmURL+":warp?n=1", "Find somewhere to jump", "outline") + "\n\n*Every star's page has a* Hyperjump here *button.*\n"
	} else {
		out += "A hyperjump crosses the whole galaxy but takes a full tank: yours is full " + inAbout(full) + ".\n"
	}
	out += "\n## Share your day\n\nSelect the box, copy it into a chat, and dare your friends to beat it:\n\n" + shareCard(e, height)
	return out
}

// shareCard is a short summary of an explorer's day, to paste into a chat,
// in the spirit of a daily puzzle's result: the day, the streak, today's
// claims, the best of them, rank and fuel, and a link back.
func shareCard(e *Explorer, height int64) string {
	day := dayOf(height)
	start := day * blocksPerDay
	count, pts, bounties := 0, int64(0), 0
	var best *Discovery
	bestFound := foundNothing
	for d := e.Latest; d != nil && d.Height >= start && count < 50; d = d.Prev {
		count++
		pts += d.Points
		if d.Bounty {
			bounties++
		}
		if best == nil || d.Points > best.Points {
			best = d
		}
		if d.Found > bestFound {
			bestFound = d.Found
		}
	}

	out := "Yonder · day " + itoa(day)
	if s := streakNow(e, height); s > 1 {
		out += " · 🔥 " + itoa(s) + " days in a row"
	}
	out += "\n"
	if count == 0 {
		out += "No stars claimed yet today\n"
	} else {
		out += "Today: " + plural(count, "star") + ", " + itoa(pts) + " points"
		if bounties > 0 {
			out += " · bounty ✓"
		}
		out += "\n⭐ " + starLabel(best) + " (" + classLetters[best.Class:best.Class+1] + ") · " + itoa(best.Points) + " points\n"
		if bestFound != foundNothing {
			out += foundIcons[bestFound] + " Found " + foundNames[bestFound] + "\n"
		}
	}
	fuel, tank := fuelAt(e, height), tankOf(e)
	lit := (fuel*10 + tank/2) / tank
	bar := ""
	for i := int64(0); i < 10; i++ {
		if i < lit {
			bar += "🟩"
		} else {
			bar += "⬛"
		}
	}
	out += rankNames[rankOf(e.Points)] + " · " + itoa(e.Points) + " points · " + bar + " fuel\n"
	if e.Fleet != fleetNone {
		out += fleetTag(e.Fleet) + " · " + fleetStanding() + "\n"
	}
	link := "gno.land" + realmURL
	if web := currentNetwork().web; web != "" {
		link = web + realmURL
	}
	return "```\n" + out + link + "\n```\n"
}
