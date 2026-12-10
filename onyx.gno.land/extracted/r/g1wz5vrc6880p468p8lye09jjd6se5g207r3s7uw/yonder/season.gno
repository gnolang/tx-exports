package yonder

import (
	"chain/runtime"
)

// The season: the fleet race has a finish line. Season 1 closes seasonDays
// after Yonder went live, and the fleet with more points then wins, for
// good. The fleets keep scoring afterwards; only the result is frozen.
//
// Nothing runs on its own at the finish line, so the result is written by
// the first claim or enlistment after it, before that call changes any
// score. Until then nothing has changed since the finish, so the pages work
// out the very same result from the live scores.

// seasonDays is how long Season 1 lasts.
const seasonDays = 5

// SeasonResult is how Season 1 ended.
type SeasonResult struct {
	Winner int // fleetNone on a tie
	Points [fleetCount]int64
	Pilots [fleetCount]int64
	Top    *Explorer // the winning fleet's best pilot, or nil
}

var (
	seasonEnd int64         // the block Season 1 ends at
	season    *SeasonResult // written once, by the first change after the end
)

func init() {
	seasonEnd = runtime.ChainHeight() + seasonDays*blocksPerDay
}

// seasonNow is Season 1's result, or nil while it is still running.
func seasonNow(height int64) *SeasonResult {
	if season != nil {
		return season
	}
	if height < seasonEnd {
		return nil
	}
	return tallySeason()
}

// tallySeason reads the result from the scores as they stand.
func tallySeason() *SeasonResult {
	r := &SeasonResult{Winner: leadingFleet(), Points: fleetPoints, Pilots: fleetPilots}
	if r.Winner != fleetNone {
		for _, e := range leaders {
			if e.Fleet == r.Winner {
				r.Top = e
				break
			}
		}
	}
	return r
}

// closeSeason freezes the result once the season is over. Claims and
// enlistments call it before they change any score.
func closeSeason(height int64) {
	if season != nil || height < seasonEnd {
		return
	}
	season = tallySeason()
	var by address
	if season.Top != nil {
		by = season.Top.Addr
	}
	addNews(&Event{Height: seasonEnd, By: by, Kind: newsSeason, Arg: seasonHeadline(season)})
}

// seasonScore is "412 to 388", the winner's points first.
func seasonScore(r *SeasonResult) string {
	a, z := r.Points[fleetAmber], r.Points[fleetAzure]
	if r.Winner == fleetAzure {
		a, z = z, a
	}
	return itoa(a) + " to " + itoa(z)
}

// seasonHeadline is the result in one sentence.
func seasonHeadline(r *SeasonResult) string {
	switch {
	case r.Pilots[fleetAmber]+r.Pilots[fleetAzure] == 0:
		return "Season 1 ended with no pilots in either fleet"
	case r.Winner == fleetNone:
		return "Season 1 ended in a tie, " + seasonScore(r)
	}
	return fleetNames[r.Winner] + " won Season 1, " + seasonScore(r)
}

// untilEnd says how long until the season ends: "in about 2 days and 5 hours".
func untilEnd(height int64) string {
	left := seasonEnd - height
	if left < blocksPerDay {
		return inAbout(left)
	}
	hours := (left*24 + blocksPerDay/2) / blocksPerDay // rounded to the nearest hour
	days := hours / 24
	hours %= 24
	out := "in about " + plural(int(days), "day")
	if hours > 0 {
		out += " and " + plural(int(hours), "hour")
	}
	return out
}

// seasonSection is the season's line on the home page: the countdown, or
// the result.
func seasonSection(height int64) string {
	r := seasonNow(height)
	if r == nil {
		return "⏳ **Season 1 ends " + untilEnd(height) + ".** The fleet ahead then wins, and goes into the [Hall of records](" + realmURL + ":explorers#hall-of-records) for good.\n\n"
	}
	out := "> [!SUCCESS]\n> 🏁 **" + seasonHeadline(r) + ".**"
	if r.Winner != fleetNone {
		out += " " + fleetIcons[r.Winner] + " Congratulations to every " + fleetNames[r.Winner] + " pilot"
		if r.Top != nil {
			out += ", and to its top pilot, " + explorerLink(r.Top.Addr)
		}
		out += "."
	}
	return out + "\n>\n> The fleets keep scoring: the bar below is the all-time race.\n\n"
}

// seasonNote is the season in a few words, for the cockpit.
func seasonNote(height int64) string {
	if r := seasonNow(height); r != nil {
		return "🏁 " + seasonHeadline(r) + "."
	}
	return "⏳ Season 1 ends " + untilEnd(height) + "."
}

// seasonRecord is the Hall of records row.
func seasonRecord(height int64) string {
	r := seasonNow(height)
	switch {
	case r == nil:
		return "| Season 1 champions | *decided " + untilEnd(height) + "* | |\n"
	case r.Winner == fleetNone:
		return "| Season 1 champions | *" + seasonHeadline(r) + "* | |\n"
	}
	top := ""
	if r.Top != nil {
		top = "top pilot " + explorerLink(r.Top.Addr)
	}
	return "| Season 1 champions | " + fleetTag(r.Winner) + ", " + seasonScore(r) + " | " + top + " |\n"
}

// seasonJSON is the season, for the API.
func seasonJSON(height int64) string {
	out := "{\"number\":1,\"endsAt\":" + itoa(seasonEnd)
	r := seasonNow(height)
	if r == nil {
		return out + ",\"over\":false}"
	}
	top := "null"
	if r.Top != nil {
		top = jstr(r.Top.Addr.String())
	}
	return out + ",\"over\":true,\"winner\":" + jstr(fleetKeys[r.Winner]) +
		",\"points\":{\"amber\":" + itoa(r.Points[fleetAmber]) + ",\"azure\":" + itoa(r.Points[fleetAzure]) + "}" +
		",\"pilots\":{\"amber\":" + itoa(r.Pilots[fleetAmber]) + ",\"azure\":" + itoa(r.Pilots[fleetAzure]) + "}" +
		",\"topPilot\":" + top + "}"
}
