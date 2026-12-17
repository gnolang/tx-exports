package yonder

import (
	"chain"
	"chain/runtime"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
	"gno.land/p/nt/avl/v0"
)

// First to discover: the one thing Yonder stores. The universe itself is
// computed, but who found each star first is history, so it is kept on
// chain. Anyone with a wallet can claim a star nobody has claimed; rare
// stars and habitable worlds are worth more points.

// Discovery is one claimed star.
type Discovery struct {
	X, Y   int64
	Name   string
	Class  cosmos.Class
	By     address
	Height int64
	Points int64 // doubled when it matched the day's bounty

	Bounty   bool   // matched the bounty of the day it was claimed
	Featured bool   // was the star of the day when claimed
	Found    int    // what the discoverer found on arrival (see arrival.gno)
	Nickname string // the two-word name its discoverer gave it, if any

	// Prev is the same explorer's find before this one: following it from
	// Explorer.Latest walks their logbook, newest first. A pointer costs a
	// few bytes, where a logbook tree cost about 2 KB of storage per claim.
	Prev *Discovery
}

// Explorer is everything one address has found.
type Explorer struct {
	Addr   address
	Points int64
	Count  int64      // how many stars they have discovered
	Best   *Discovery // the find worth the most points
	Latest *Discovery // their newest find; follow Prev for the older ones
	Last   int64      // block of the latest find

	Classes uint8  // bit c set: has discovered a star of class c (0 = O)
	Badges  uint16 // bit b set: has earned badge b (see game.gno)

	// The ship (see ship.gno): where it is parked, and its fuel as it was
	// at block FuelAt; fuel refills over time from there.
	ShipX, ShipY int64
	Fuel, FuelAt int64

	// The daily streak (see game.gno): how many days in a row they have
	// claimed a star, up to StreakDay, and their longest run.
	Streak, StreakDay, BestStreak int64

	Fleet int // the side they fly for, if they have enlisted (see fleet.gno)
}

const recentMax = 10

var (
	// discoveries holds every claim under "sx,sy/x,y": its sector, then its
	// cell. One tree serves both a lookup by cell and the galaxy map's scan
	// of a sector (every key from "sx,sy/" up to "sx,sy0"), so a claim
	// writes one tree, not two.
	discoveries = avl.NewTree()
	explorers   = avl.NewTree() // address -> *Explorer
	recent      []*Discovery    // newest last
	// leaders is the top of the leaderboard, best first, kept up to date by
	// each claim. Reading every explorer to sort them would cost more with
	// every new player, until the page stopped loading.
	leaders []*Explorer
)

// leaderMax is how many explorers the leaderboard holds.
const leaderMax = 50

// Discover flies the caller's ship to the star at (x, y) and claims it: the
// first person to claim a star is recorded as its discoverer for good. The
// first claim is free and can be anywhere; after that the flight costs fuel,
// 1 for every 10 cells (see ship.gno). It must be called from a wallet, not
// from another contract, and each explorer can make one discovery per block.
func Discover(cur realm, x, y int64) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("discoveries are made by people: call Discover from your wallet")
	}
	s, ok := cosmos.SystemAt(x, y)
	if !ok {
		panic("there is no star at (" + itoa(x) + ", " + itoa(y) + ")")
	}
	key := discoveryKey(x, y)
	if v := discoveries.Get(key); v != nil {
		panic(s.Name + " was already discovered by " + v.(*Discovery).By.String())
	}
	caller := prev.Address()
	height := runtime.ChainHeight()
	closeSeason(height) // before this claim changes any score
	if day, ok := reservedFor(x, y, dayOf(height)); ok {
		panic(s.Name + " is being kept as the star of the day " + plural(int(day-dayOf(height)), "day") + " from now: claim it then")
	}
	e := explorerOf(caller)
	cost := int64(0)
	if e == nil {
		// The first claim lands the ship, with a full tank.
		e = &Explorer{Addr: caller, Fuel: tankSizes[0], FuelAt: height}
		explorers.Set(caller.String(), e)
	} else {
		if e.Last == height {
			panic("one discovery per block: wait a few seconds and try again")
		}
		cost = flightCost(e, x, y, height, s.Name)
		spendFuel(e, height, cost)
	}
	e.ShipX, e.ShipY = x, y

	pts, bounty := worth(s, height)
	fx, fy := featured(dayOf(height))
	found := arrivalFind(x, y, height, caller)
	d := &Discovery{X: x, Y: y, Name: s.Name, Class: s.Star.Class, By: caller, Height: height, Points: pts + foundPoints[found], Bounty: bounty, Featured: fx == x && fy == y, Found: found}
	discoveries.Set(key, d)
	rankBefore, badgesBefore, streakBefore := rankOf(e.Points), e.Badges, e.Streak
	countStreak(e, dayOf(height))
	earnBadges(e, s, d)
	e.Count++
	d.Prev, e.Latest = e.Latest, d
	e.Points += d.Points
	e.Last = height
	if e.Best == nil || d.Points > e.Best.Points {
		e.Best = d
	}
	promote(e)
	scoreFleet(e, d)
	recent = append(recent, d)
	if len(recent) > recentMax {
		recent = recent[len(recent)-recentMax:]
	}
	noteClaim(e, s, d, rankBefore, badgesBefore, streakBefore)
	chain.Emit("Discovery", "x", itoa(x), "y", itoa(y), "name", s.Name, "by", caller.String(), "points", itoa(d.Points), "bounty", boolText(d.Bounty), "found", foundNames[found], "fuel", itoa(cost))
}

// classPoints rewards rarity: an O star is about a thousand times rarer
// than a red dwarf.
var classPoints = [7]int64{50, 25, 10, 4, 3, 2, 1}

// discoveryPoints is what finding s is worth: its star's rarity plus 10 for
// each world that could hold liquid water.
func discoveryPoints(s cosmos.System) int64 {
	pts := classPoints[s.Star.Class]
	for _, p := range s.Planets {
		if p.Habitable() {
			pts += 10
		}
	}
	return pts
}

// DiscoveredBy returns who discovered the star at (x, y) and at which block,
// so other realms can build on the record.
func DiscoveredBy(x, y int64) (by address, height int64, ok bool) {
	if d := discoveryAt(x, y); d != nil {
		return d.By, d.Height, true
	}
	return "", 0, false
}

func discoveryAt(x, y int64) *Discovery {
	if v := discoveries.Get(discoveryKey(x, y)); v != nil {
		return v.(*Discovery)
	}
	return nil
}

func explorerOf(a address) *Explorer {
	if v := explorers.Get(a.String()); v != nil {
		return v.(*Explorer)
	}
	return nil
}

func coordKey(x, y int64) string { return itoa(x) + "," + itoa(y) }

// discoveryKey is where the claim on cell (x, y) lives in discoveries.
func discoveryKey(x, y int64) string {
	sx, sy := cosmos.SectorOf(x, y)
	return coordKey(sx, sy) + "/" + coordKey(x, y)
}

// topExplorers returns up to k explorers with the most points (ties go to
// the one who reached the score first).
func topExplorers(k int) []*Explorer {
	if k > len(leaders) {
		k = len(leaders)
	}
	return leaders[:k]
}

// promote moves e to its place on the leaderboard after a claim. Points only
// go up, so nobody else's place can improve without a claim of their own.
func promote(e *Explorer) {
	i := 0
	for i < len(leaders) && leaders[i] != e {
		i++
	}
	if i == len(leaders) {
		switch {
		case len(leaders) < leaderMax:
			leaders = append(leaders, e)
		case ahead(e, leaders[i-1]):
			i--
		default:
			return
		}
	}
	for i > 0 && ahead(e, leaders[i-1]) {
		leaders[i] = leaders[i-1]
		i--
	}
	leaders[i] = e
}

func ahead(a, b *Explorer) bool {
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	return a.Last < b.Last
}

// shortAddr shows the start and end of an address: g1wz5v…s7uw.
func shortAddr(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func explorerLink(a address) string {
	return "[" + who(a) + "](" + realmURL + ":explorer/" + a.String() + ")"
}

func boolText(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// starLabel is a star's name with the name its discoverer gave it, if any.
func starLabel(d *Discovery) string {
	if d.Nickname != "" {
		return d.Name + " (" + d.Nickname + ")"
	}
	return d.Name
}

// claimURL opens the wallet form for Discover with the coordinates filled in.
func claimURL(x, y int64) string {
	return realmURL + "$help&func=Discover&x=" + itoa(x) + "&y=" + itoa(y)
}

// discoveryBlock is the discovery part of a system page.
func discoveryBlock(s cosmos.System, height int64) string {
	if d := discoveryAt(s.X, s.Y); d != nil {
		cert := render.Certificate{Star: s, By: who(d.By), Nickname: d.Nickname, Height: d.Height, Points: d.Points,
			Network: currentNetwork().chainID, Bounty: d.Bounty, StarOfDay: d.Featured, Found: foundNames[d.Found]}
		out := render.Image("Certificate of discovery: "+s.Name+", first seen by "+who(d.By)+" at block "+itoa(d.Height), render.CertificateSVG(cert)) + "\n\n"
		out += "**Discovered** by " + explorerLink(d.By) + " at block " + itoa(d.Height) + " · worth " + itoa(d.Points) + " points"
		if d.Bounty {
			out += " (a daily bounty, doubled)"
		}
		if d.Featured {
			out += " · claimed as the star of the day"
		}
		out += "\n\n**Found on arrival:** "
		if d.Found == foundNothing {
			out += "*" + foundLines[foundNothing] + ".*"
		} else {
			out += foundIcons[d.Found] + " " + foundLines[d.Found] + ", **+" + itoa(foundPoints[d.Found]) + " points**."
		}
		out += "\n\n" + postcardButton(s, "")
		if d.Nickname == "" {
			out += " " + button(nameURL(s.X, s.Y), "Name this star", "outline")
		}
		return out + " " + button(realmURL+":explorers", "Top explorers", "outline") + "\n\n"
	}
	if day, ok := reservedFor(s.X, s.Y, dayOf(height)); ok {
		return "> [!NOTE]\n> **Reserved.** " + s.Name + " will be the star of the day " + plural(int(day-dayOf(height)), "day") + " from now. Nobody can claim it before then.\n\n" +
			postcardButton(s, "outline") + "\n\n"
	}
	pts, bounty := worth(s, height)
	out := "> [!TIP]\n> **Undiscovered.** Nobody has claimed " + s.Name + " yet. Be the first and earn **" + itoa(pts) + " points**"
	if bounty {
		out += ": it matches **today's bounty**, " + bountyTexts[bountyOf(dayOf(height))] + ", so its points are doubled"
	}
	out += ". The discoverer may also name it.\n>\n> **Something may be waiting** for whoever lands first: beacons, probes, wrecks, even alien relics. You only find out when you arrive.\n>\n> Flying here costs 1 fuel for every 10 cells from your ship; your first claim takes none. "
	out += "Your [cockpit](" + realmURL + ":cockpit) shows your fuel.\n\n"
	return out + button(claimURL(s.X, s.Y), "Fly here and claim", "") + " " + button(jumpURL(s.X, s.Y), "Hyperjump here (full tank)", "outline") + " " + postcardButton(s, "outline") + "\n\n"
}

// pointsTable lists what each kind of star is worth.
func pointsTable() string {
	out := "| Star | Points |\n|---|---|\n"
	for c := cosmos.Class(0); c <= cosmos.ClassM; c++ {
		out += "| " + capitalise(starWords[c]) + " (class " + classLetters[c:c+1] + ") | " + itoa(classPoints[c]) + " |\n"
	}
	out += "| Each habitable world | +10 |\n"
	out += "| Matches the daily bounty | points doubled |\n\n"
	return out + "Hot stars are rare and scattered anywhere: warp, wander the galaxy map, and look for blue glows.\n\n"
}

// renderExplorers is the leaderboard.
func renderExplorers() string {
	out := "# Top explorers\n\n"
	out += plural(discoveries.Size(), "star") + " discovered by " + plural(explorers.Size(), "explorer") + " so far. "
	out += "Find a star nobody has claimed, press **Fly here and claim** on its page or in your [cockpit](" + realmURL + ":cockpit), and sign with your wallet.\n\n"
	out += "New here? Read [How to play](" + realmURL + ":guide).\n\n"
	out += "<gno-details summary=\"How points work\">\n\n" + pointsTable() + "</gno-details>\n\n"

	out += "**Fleet race:** 🔶 Amber **" + itoa(fleetPoints[fleetAmber]) + "** · 🔷 Azure **" + itoa(fleetPoints[fleetAzure]) + "** · " + fleetStanding() + ".\n\n"

	top := topExplorers(10)
	if len(top) == 0 {
		out += "*No discoveries yet. The whole galaxy is waiting.*\n\n"
	} else {
		out += "| # | Explorer | Points | Best find |\n|---|---|---|---|\n"
		for i, e := range top {
			b := e.Best
			out += "| " + medal(i) + " | " + fleetIcons[e.Fleet] + " " + explorerLink(e.Addr) + " · " + rankNames[rankOf(e.Points)] + " | **" + itoa(e.Points) + "** · " + plural(int(e.Count), "find") +
				" | [" + starLabel(b) + "](" + systemURL(b.X, b.Y) + ") |\n"
		}
		out += "\n*Badges, streaks and every find are in each explorer's logbook: click a name.*\n"
		out += "\n"
	}
	out += "## Hall of records\n\n" + recordsTable()
	out += "## Latest discoveries\n\n" + latestList()
	return out
}

// medal is a leaderboard place: a medal for the top three.
func medal(i int) string {
	switch i {
	case 0:
		return "🥇"
	case 1:
		return "🥈"
	case 2:
		return "🥉"
	}
	return itoa(int64(i + 1))
}

// latestList is the newest discoveries, newest first.
func latestList() string {
	if len(recent) == 0 {
		return "*None yet.*\n\n"
	}
	out := ""
	for i := len(recent) - 1; i >= 0; i-- {
		d := recent[i]
		out += "- [" + starLabel(d) + "](" + systemURL(d.X, d.Y) + ") by " + explorerLink(d.By) + ", block " + itoa(d.Height) + " · " + itoa(d.Points) + " pts"
		if d.Bounty {
			out += " · bounty"
		}
		if d.Found != foundNothing {
			out += " · " + foundIcons[d.Found]
		}
		out += "\n"
	}
	return out + "\n"
}

// renderExplorer is one explorer's logbook.
func renderExplorer(addr string) string {
	v := explorers.Get(addr)
	if v == nil {
		return "# Explorer\n\n`" + plain(addr) + "` has not discovered any stars yet. The first discovery can be anywhere and takes no ship fuel.\n\n" + button(startURL(), startLabel, "") + " " + button(realmURL+":warp?n=1", "Warp somewhere new", "outline") + " " + button(realmURL+":guide", "How to play", "outline") + "\n"
	}
	e := v.(*Explorer)
	r := rankOf(e.Points)
	out := "# " + rankNames[r] + " " + who(e.Addr) + "\n\n"
	next, to := "", int64(0)
	if r+1 < len(rankNames) {
		next, to = rankNames[r+1], rankPoints[r+1]
	}
	out += render.Image(rankNames[r]+" "+who(e.Addr)+": "+itoa(e.Points)+" points and the star classes discovered so far", render.CollectionSVG(rankNames[r], next, e.Points, rankPoints[r], to, e.Classes, int64(len(e.Addr.String())))) + "\n\n"
	out += "`" + e.Addr.String() + "` · **" + plural(int(e.Count), "discovery") + "** · **" + itoa(e.Points) + "** points"
	if s := streakNow(e, runtime.ChainHeight()); s > 1 {
		out += " · 🔥 " + itoa(s) + " days in a row"
	}
	if e.BestStreak > 1 {
		out += " (best " + itoa(e.BestStreak) + ")"
	}
	if e.Fleet != fleetNone {
		out += " · " + fleetTag(e.Fleet)
	}
	out += " · [cockpit](" + cockpitURL(e.Addr) + ")"
	if name := username(e.Addr); name != "" {
		out += " · [gno.land profile](/u/" + name + ")"
	}
	out += "\n\n## Badges\n\n"
	out += render.Image(plural(badgeCountOf(e), "badge")+" of "+itoa(badgeCount)+" earned", render.BadgesSVG(badgeNames[:], e.Badges, int64(len(addr)))) + "\n\n"
	todo := ""
	for b := 0; b < badgeCount; b++ {
		if !hasBadge(e, b) {
			todo += "- **" + badgeNames[b] + "**: " + badgeHow[b] + "\n"
		}
	}
	if todo == "" {
		out += "*Every badge earned. A true Legend of the galaxy.*\n"
	} else {
		out += "<gno-details summary=\"How to earn the rest\">\n\n" + todo + "\n</gno-details>\n"
	}
	out += "\n## Logbook\n\n| Star | Type | Block | Points |\n|---|---|---|---|\n"
	addr = e.Addr.String()
	shown := 0
	for d := e.Latest; d != nil && shown < 50; d = d.Prev {
		pts := itoa(d.Points)
		if d.Bounty {
			pts += " (bounty)"
		}
		if d.Found != foundNothing {
			pts += " " + foundIcons[d.Found]
		}
		out += "| [" + starLabel(d) + "](" + systemURL(d.X, d.Y) + ") | " + kindOf(d.Class) + " | " + itoa(d.Height) + " | " + pts + " |\n"
		shown++
	}
	if e.Count > 50 {
		out += "\n*Showing the latest 50.*\n"
	}
	return out + "\n" + button(cockpitURL(e.Addr), "Cockpit", "") + " " + button(realmURL+":explorers", "Top explorers", "outline") + "\n"
}

// plural writes a count with its noun: "1 star", "2 stars", "3 discoveries".
func plural(k int, noun string) string {
	if k == 1 {
		return "1 " + noun
	}
	if noun == "discovery" {
		return itoa(int64(k)) + " discoveries"
	}
	return itoa(int64(k)) + " " + noun + "s"
}

// postURL is Yonder Post, a separate realm that sends postcards from
// Yonder's stars. Yonder only links to it; Yonder Post imports Yonder.
const postURL = "/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonderpost"

func postcardButton(s cosmos.System, variant string) string {
	if variant == "" {
		variant = "outline"
	}
	return button(postURL+":write/"+itoa(s.X)+"/"+itoa(s.Y), "Send a postcard from here", variant)
}
