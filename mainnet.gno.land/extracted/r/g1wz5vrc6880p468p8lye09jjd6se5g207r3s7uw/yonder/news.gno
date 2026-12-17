package yonder

import (
	"chain/runtime"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// News and records: the galaxy's highlights, written as claims happen, so
// the home page can show a living galaxy without searching every discovery.
//
// News is the latest notable events (not every claim: the rare, the first
// and the hard-won). Records are firsts that can never be taken away, plus
// two that can be beaten: the richest find and the longest daily streak.

const newsMax = 12

// Kinds of news.
const (
	newsJoined   = iota // an explorer's first claim
	newsRare            // an O, B or A star
	newsLife            // a habitable world
	newsToday           // the star of the day
	newsRank            // reached a new rank; Arg is the rank
	newsRecord          // set a record; Arg is the record
	newsStreak          // a streak of 3, 7, 14, 30... days; Arg is the days
	newsSpectrum        // collected all seven star classes
	newsNamed           // named a star; Arg is the name
	newsFound           // found a probe, a wreck or a relic on arrival; Arg is the find
	newsFleet           // enlisted; Arg is the fleet's name, and there is no star
	newsLead            // their points put a fleet ahead; Arg is its name, no star
	newsSeason          // the season ended; Arg is the result, By its top pilot, no star
)

// Event is one line of galaxy news.
type Event struct {
	Height int64
	By     address
	Kind   int
	X, Y   int64
	Name   string // the star's name
	Arg    string
}

var (
	news []*Event // newest last, at most newsMax

	firstFind    *Discovery    // the first star anyone claimed
	firstOfClass [7]*Discovery // the first of each star class
	firstLife    *Discovery    // the first star with a habitable world
	firstRelic   *Discovery    // the first alien relic found on arrival
	richest      *Discovery    // the most points for one claim
	streakBy     address       // the longest daily streak, and who made it
	streakDays   int64
)

// kindOf names a star class plainly: "blue giant", "white star".
func kindOf(c cosmos.Class) string { return cosmos.Star{Class: c}.Kind() }

func addNews(ev *Event) {
	news = append(news, ev)
	if len(news) > newsMax {
		news = news[len(news)-newsMax:]
	}
}

// noteClaim writes the news and records for discovery d of system s by e.
// rankBefore, badgesBefore and streakBefore are e's before the claim.
func noteClaim(e *Explorer, s cosmos.System, d *Discovery, rankBefore int, badgesBefore uint16, streakBefore int64) {
	ev := func(kind int, arg string) {
		addNews(&Event{Height: d.Height, By: d.By, Kind: kind, X: d.X, Y: d.Y, Name: d.Name, Arg: arg})
	}
	if e.Count == 1 {
		ev(newsJoined, "")
	}

	// Records.
	if firstFind == nil {
		firstFind = d
	}
	if firstOfClass[d.Class] == nil {
		firstOfClass[d.Class] = d
		if d.Class <= cosmos.ClassA {
			ev(newsRecord, "first "+kindOf(d.Class)+" ever claimed")
		}
	}
	life := hasHabitable(s)
	if life && firstLife == nil {
		firstLife = d
		ev(newsRecord, "first habitable world ever claimed")
	}
	if d.Found == foundRelic && firstRelic == nil {
		firstRelic = d
		ev(newsRecord, "first alien relic ever found")
	} else if d.Found >= foundProbe {
		ev(newsFound, foundNames[d.Found])
	}
	if richest == nil || d.Points > richest.Points {
		if richest != nil && richest.By != d.By {
			ev(newsRecord, "richest find: "+itoa(d.Points)+" points")
		}
		richest = d
	}
	if e.Streak > streakDays {
		if e.Streak >= streakBadgeDays && streakBy != e.Addr {
			ev(newsRecord, "longest streak: "+itoa(e.Streak)+" days")
		}
		streakBy, streakDays = e.Addr, e.Streak
	}

	// Highlights.
	switch {
	case d.Featured:
		ev(newsToday, "")
	case d.Class <= cosmos.ClassA && firstOfClass[d.Class] != d:
		ev(newsRare, "")
	case life && firstLife != d:
		ev(newsLife, "")
	}
	if r := rankOf(e.Points); r > rankBefore {
		ev(newsRank, rankNames[r])
	}
	if e.Streak != streakBefore && isStreakMilestone(e.Streak) {
		ev(newsStreak, itoa(e.Streak))
	}
	if e.Badges&(1<<badgeSpectrum) != 0 && badgesBefore&(1<<badgeSpectrum) == 0 {
		ev(newsSpectrum, "")
	}
}

// isStreakMilestone: 3 days, a week, two weeks, then every 30 days.
func isStreakMilestone(days int64) bool {
	return days == 3 || days == 7 || days == 14 || days > 0 && days%30 == 0
}

// newsLine writes one event for the home page.
func newsLine(ev *Event, height int64) string {
	star := "[" + ev.Name + "](" + systemURL(ev.X, ev.Y) + ")"
	by := explorerLink(ev.By)
	out := ""
	switch ev.Kind {
	case newsJoined:
		out = "🚀 " + by + " joined the galaxy, landing at " + star
	case newsRare:
		v := discoveryAt(ev.X, ev.Y)
		kind := "a rare star"
		if v != nil {
			kind = "a " + kindOf(v.Class)
		}
		out = "✨ " + by + " claimed " + kind + ", " + star
	case newsLife:
		out = "🌍 " + by + " found a habitable world at " + star
	case newsToday:
		out = "⭐ " + by + " took the star of the day, " + star
	case newsRank:
		out = "🎖️ " + by + " is now a **" + ev.Arg + "**"
	case newsRecord:
		out = "🏆 " + by + " set a record: **" + ev.Arg + "**, " + star
	case newsStreak:
		out = "🔥 " + by + " has claimed stars " + ev.Arg + " days in a row"
	case newsSpectrum:
		out = "🌈 " + by + " has found all seven kinds of star, O to M"
	case newsNamed:
		out = "🖋️ " + by + " named " + star + " *" + ev.Arg + "*"
	case newsFound:
		icon := "🛰️"
		for k := foundProbe; k < foundKinds; k++ {
			if foundNames[k] == ev.Arg {
				icon = foundIcons[k]
			}
		}
		out = icon + " " + by + " landed at " + star + " and found **" + ev.Arg + "**"
	case newsFleet:
		out = fleetIcon(ev.Arg) + " " + by + " joined the **" + ev.Arg + "**"
	case newsLead:
		out = "⚔️ " + fleetIcon(ev.Arg) + " **" + ev.Arg + "** takes the lead, thanks to " + by
	case newsSeason:
		out = "🏁 **" + ev.Arg + "**"
		if ev.By.IsValid() {
			out += ", led by top pilot " + by
		}
	}
	return out + " · " + ago(height-ev.Height) + "\n"
}

// newsList is the latest news, newest first, up to k lines.
func newsList(k int, height int64) string {
	out := ""
	for i := len(news) - 1; i >= 0 && k > 0; i-- {
		out += "- " + newsLine(news[i], height)
		k--
	}
	return out
}

// ago says how long ago a number of blocks was: "just now", "12 minutes ago".
func ago(blocks int64) string {
	switch s := inAbout(blocks); s {
	case "in a moment":
		return "just now"
	default:
		return s[len("in "):] + " ago"
	}
}

// recordsTable is the Hall of records.
func recordsTable() string {
	if firstFind == nil {
		return "*No records yet: the first star anyone claims sets the first one.*\n\n"
	}
	row := func(record string, d *Discovery, extra string) string {
		if d == nil {
			return "| " + record + " | *open: be the first* | |\n"
		}
		return "| " + record + " | " + explorerLink(d.By) + " | [" + starLabel(d) + "](" + systemURL(d.X, d.Y) + ")" + extra + " |\n"
	}
	out := "| Record | Held by | Star |\n|---|---|---|\n"
	out += row("First star ever claimed", firstFind, "")
	for c := cosmos.ClassO; c <= cosmos.ClassA; c++ {
		out += row("First "+kindOf(c), firstOfClass[c], "")
	}
	out += row("First habitable world", firstLife, "")
	out += row("First alien relic", firstRelic, "")
	out += row("Richest find", richest, " · "+itoa(richest.Points)+" points")
	out += seasonRecord(runtime.ChainHeight())
	if streakDays > 1 {
		out += "| Longest streak | " + explorerLink(streakBy) + " | " + itoa(streakDays) + " days in a row |\n"
	} else {
		out += "| Longest streak | *open: claim on two days in a row* | |\n"
	}
	return out + "\n*Firsts and the season's result are kept forever. The richest find and the longest streak stand until someone beats them.*\n\n"
}
