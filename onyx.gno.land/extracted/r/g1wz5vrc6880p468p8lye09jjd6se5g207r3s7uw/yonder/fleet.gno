package yonder

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
)

// The fleet race: every explorer may fly for Amber or Azure. A fleet's score
// is the points of all its pilots, so each claim, even a first one, counts
// for a side. A side is chosen once. The points a pilot earned before
// enlisting come with them, so nobody loses by claiming first.

const (
	fleetNone = iota
	fleetAmber
	fleetAzure
	fleetCount
)

// fleetGap is the most pilots one fleet may be ahead of the other by, so
// that everyone cannot pile into one side and end the race.
const fleetGap = 3

var (
	fleetNames = [fleetCount]string{"", "Amber Fleet", "Azure Fleet"}
	fleetKeys  = [fleetCount]string{"", "amber", "azure"}
	fleetIcons = [fleetCount]string{"", "🔶", "🔷"}

	fleetPoints [fleetCount]int64
	fleetPilots [fleetCount]int64
	fleetLead   int // the fleet that last went ahead, for the news
)

// Enlist puts the caller in a fleet, "amber" or "azure", for good. Claim a
// star first (the first one is free): that is what makes you a pilot.
func Enlist(cur realm, fleet string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("fleets are crewed by people: call Enlist from your wallet")
	}
	f := fleetNamed(fleet)
	if f == fleetNone {
		panic("choose a fleet: amber or azure")
	}
	e := explorerOf(prev.Address())
	if e == nil {
		panic("claim your first star before joining a fleet: it can be anywhere and takes no ship fuel")
	}
	if e.Fleet != fleetNone {
		panic("you already fly for " + fleetNames[e.Fleet] + ": a side is chosen once")
	}
	if other := rival(f); fleetPilots[f] >= fleetPilots[other]+fleetGap {
		panic(fleetNames[f] + " has " + itoa(fleetPilots[f]-fleetPilots[other]) + " more pilots than " + fleetNames[other] + ": the race needs you in " + fleetNames[other])
	}
	height := runtime.ChainHeight()
	closeSeason(height) // before this pilot changes any score
	e.Fleet = f
	fleetPilots[f]++
	fleetPoints[f] += e.Points
	addNews(&Event{Height: height, By: e.Addr, Kind: newsFleet, Arg: fleetNames[f]})
	noteLead(e.Addr, height)
	chain.Emit("Enlisted", "by", e.Addr.String(), "fleet", fleetKeys[f], "points", itoa(e.Points))
}

// fleetNamed reads "amber" or "azure", in any case.
func fleetNamed(s string) int {
	s = strings.TrimSpace(s)
	for f := fleetAmber; f < fleetCount; f++ {
		if strings.EqualFold(s, fleetKeys[f]) {
			return f
		}
	}
	return fleetNone
}

func rival(f int) int {
	if f == fleetAmber {
		return fleetAzure
	}
	return fleetAmber
}

// leadingFleet is the fleet with more points, or fleetNone on a tie.
func leadingFleet() int {
	switch {
	case fleetPoints[fleetAmber] > fleetPoints[fleetAzure]:
		return fleetAmber
	case fleetPoints[fleetAzure] > fleetPoints[fleetAmber]:
		return fleetAzure
	}
	return fleetNone
}

// scoreFleet adds a claim's points to the claimant's fleet.
func scoreFleet(e *Explorer, d *Discovery) {
	if e.Fleet == fleetNone {
		return
	}
	fleetPoints[e.Fleet] += d.Points
	noteLead(e.Addr, d.Height)
}

// noteLead writes the news when the lead changes hands.
func noteLead(by address, height int64) {
	f := leadingFleet()
	if f == fleetNone || f == fleetLead {
		return
	}
	if fleetLead != fleetNone {
		addNews(&Event{Height: height, By: by, Kind: newsLead, Arg: fleetNames[f]})
	}
	fleetLead = f
}

// fleetTag is "🔷 Azure Fleet", or "" for an explorer in no fleet.
func fleetTag(f int) string {
	if f == fleetNone {
		return ""
	}
	return fleetIcons[f] + " " + fleetNames[f]
}

func fleetIcon(name string) string {
	for f := fleetAmber; f < fleetCount; f++ {
		if fleetNames[f] == name {
			return fleetIcons[f]
		}
	}
	return ""
}

func enlistURL(f int) string { return realmURL + "$help&func=Enlist&fleet=" + fleetKeys[f] }

func enlistButtons() string {
	return button(enlistURL(fleetAmber), "Join Amber Fleet", "outline") + " " + button(enlistURL(fleetAzure), "Join Azure Fleet", "outline")
}

// fleetStanding says in words who is ahead.
func fleetStanding() string {
	a, z := fleetPoints[fleetAmber], fleetPoints[fleetAzure]
	switch {
	case fleetPilots[fleetAmber]+fleetPilots[fleetAzure] == 0:
		return "No pilots yet: be the first to enlist"
	case a == z:
		return "Neck and neck"
	case a > z:
		return "Amber leads by " + itoa(a-z)
	}
	return "Azure leads by " + itoa(z-a)
}

// raceImage draws the score of the two fleets.
func raceImage() string {
	a, z := fleetPoints[fleetAmber], fleetPoints[fleetAzure]
	alt := "The fleet race: Amber " + itoa(a) + " points, Azure " + itoa(z) + " points. " + fleetStanding()
	return render.Image(alt, render.FleetRaceSVG(a, z, fleetPilots[fleetAmber], fleetPilots[fleetAzure], fleetStanding()))
}

// fleetSection is the home page's view of the race.
func fleetSection() string {
	out := "## The fleet race\n\n" + seasonSection(runtime.ChainHeight()) + raceImage() + "\n\n"
	out += "**Claimed a star already? Pick a side:** every point you earn counts for your fleet. A side is chosen once.\n\n"
	return out + enlistButtons() + "\n\n"
}

// cockpitFleet is the pilot's place in the race, or the call to choose.
func cockpitFleet(e *Explorer) string {
	if e.Fleet == fleetNone {
		return "> [!TIP]\n> **Pick your side.** " + fleetStanding() + ". " + seasonNote(runtime.ChainHeight()) + " Your " + plural(int(e.Points), "point") + " will join the fleet you choose, and so will everything you earn after. A side is chosen once.\n\n" +
			enlistButtons() + "\n\n"
	}
	return fleetIcons[e.Fleet] + " Flying for **" + fleetNames[e.Fleet] + "**: your **" + itoa(e.Points) + "** of its **" + itoa(fleetPoints[e.Fleet]) + "** points. " + fleetStanding() + ". " + seasonNote(runtime.ChainHeight()) + "\n\n"
}

// fleetsJSON is both fleets' scores, for the API.
func fleetsJSON() string {
	out := "["
	for f := fleetAmber; f < fleetCount; f++ {
		if f > fleetAmber {
			out += ","
		}
		out += "{\"fleet\":" + jstr(fleetKeys[f]) + ",\"name\":" + jstr(fleetNames[f]) + ",\"points\":" + itoa(fleetPoints[f]) + ",\"pilots\":" + itoa(fleetPilots[f]) + "}"
	}
	return out + "]"
}
