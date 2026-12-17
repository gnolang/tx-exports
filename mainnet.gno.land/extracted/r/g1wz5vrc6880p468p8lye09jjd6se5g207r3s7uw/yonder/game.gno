package yonder

import (
	"chain"
	"chain/runtime"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
	users "gno.land/r/sys/users"
)

// The game around discovery: a daily bounty, ranks, badges and star names.
// None of it needs an operator. The bounty is worked out from the day
// number, so it keeps changing for as long as the chain runs; ranks and
// badges follow from what each explorer has found.

// ---- Daily bounty ----

// bountyKinds are the day's possible targets. Each matches between about 4%
// and 18% of stars, so a bounty takes some exploring but is always out there.
const bountyKinds = 9

var bountyTexts = [bountyKinds]string{
	"a sun like our own (class G)",
	"an orange dwarf (class K)",
	"a white or yellow-white star (class A or F)",
	"a habitable world with continents and seas",
	"a habitable ocean world",
	"a world with rings",
	"an ice giant",
	"a red dwarf with a habitable world",
	"a system of six or more worlds",
}

// bountyOf is the bounty for a day: it depends on nothing but the day
// number, so it changes by itself every day, forever.
func bountyOf(day int64) int { return int(cosmos.Noise(day, 3, 7) % bountyKinds) }

// bountyMatch tells whether system s fits bounty k.
func bountyMatch(k int, s cosmos.System) bool {
	switch k {
	case 0:
		return s.Star.Class == cosmos.ClassG
	case 1:
		return s.Star.Class == cosmos.ClassK
	case 2:
		return s.Star.Class == cosmos.ClassA || s.Star.Class == cosmos.ClassF
	case 3, 4:
		want := cosmos.Terran
		if k == 4 {
			want = cosmos.Ocean
		}
		for _, p := range s.Planets {
			if p.Habitable() && p.Type == want {
				return true
			}
		}
	case 5:
		for _, p := range s.Planets {
			if p.Rings {
				return true
			}
		}
	case 6:
		for _, p := range s.Planets {
			if p.Type == cosmos.IceGiant {
				return true
			}
		}
	case 7:
		return s.Star.Class == cosmos.ClassM && hasHabitable(s)
	case 8:
		return len(s.Planets) >= 6
	}
	return false
}

func dayOf(height int64) int64 { return height / blocksPerDay }

// worth is what claiming s at this height would score: its points, doubled
// if it matches the day's bounty.
func worth(s cosmos.System, height int64) (points int64, bounty bool) {
	points = discoveryPoints(s)
	if bountyMatch(bountyOf(dayOf(height)), s) {
		return points * 2, true
	}
	return points, false
}

// ---- Ranks ----

var (
	rankNames  = [5]string{"Cadet", "Navigator", "Pathfinder", "Trailblazer", "Legend"}
	rankPoints = [5]int64{0, 20, 60, 150, 400}
)

// rankOf is the rank an explorer with this many points holds.
func rankOf(points int64) int {
	r := 0
	for i, p := range rankPoints {
		if points >= p {
			r = i
		}
	}
	return r
}

// rankLine is an explorer's points and the way to the next rank, with a
// small text bar: "12 points · ▰▰▰▰▰▰▱▱▱▱ 8 to Navigator".
func rankLine(e *Explorer) string {
	r := rankOf(e.Points)
	out := "**" + itoa(e.Points) + "** points"
	if r+1 >= len(rankNames) {
		return out + " · top rank"
	}
	from, to := rankPoints[r], rankPoints[r+1]
	lit := (e.Points - from) * 10 / (to - from)
	bar := ""
	for i := int64(0); i < 10; i++ {
		if i < lit {
			bar += "▰"
		} else {
			bar += "▱"
		}
	}
	return out + " · " + bar + " " + itoa(to-e.Points) + " to " + rankNames[r+1]
}

// ---- Badges ----

const (
	badgeFirstLight = iota
	badgeLife
	badgeGiant
	badgeRings
	badgeComet
	badgeBounty
	badgeStarOfDay
	badgeSpectrum
	badgeNamer
	badgeRegular
	badgeCount
)

var (
	badgeNames = [badgeCount]string{"First light", "Life finder", "Giant hunter", "Ring spotter", "Comet chaser", "Bounty hunter", "Star of the day", "Full spectrum", "Star namer", "Regular"}
	badgeHow   = [badgeCount]string{
		"Discover your first star",
		"Discover a star with a habitable world",
		"Discover a blue giant or a blue-white star (class O or B)",
		"Discover a system with a ringed world",
		"Discover a system with a comet",
		"Claim a star that matches the daily bounty",
		"Claim the star of the day",
		"Collect all seven star classes, O to M",
		"Name a star you discovered",
		"Claim stars on 3 days in a row",
	}
)

// earnBadges adds what discovery d of system s earns to explorer e.
func earnBadges(e *Explorer, s cosmos.System, d *Discovery) {
	e.Classes |= 1 << uint(s.Star.Class)
	e.Badges |= 1 << badgeFirstLight
	if hasHabitable(s) {
		e.Badges |= 1 << badgeLife
	}
	if s.Star.Class <= cosmos.ClassB {
		e.Badges |= 1 << badgeGiant
	}
	for _, p := range s.Planets {
		if p.Rings {
			e.Badges |= 1 << badgeRings
			break
		}
	}
	if render.HasComet(s) {
		e.Badges |= 1 << badgeComet
	}
	if d.Bounty {
		e.Badges |= 1 << badgeBounty
	}
	if d.Featured {
		e.Badges |= 1 << badgeStarOfDay
	}
	if e.Classes == 127 {
		e.Badges |= 1 << badgeSpectrum
	}
	if e.Streak >= streakBadgeDays {
		e.Badges |= 1 << badgeRegular
	}
}

// ---- Daily streak ----

// streakBadgeDays is the run of days that earns the Regular badge.
const streakBadgeDays = 3

// countStreak adds a claim on day to e's run of consecutive days with a
// claim: the next day extends it, a gap starts a new one.
func countStreak(e *Explorer, day int64) {
	switch {
	case e.Streak > 0 && day == e.StreakDay: // already claimed today
	case e.Streak > 0 && day == e.StreakDay+1:
		e.Streak++
	default:
		e.Streak = 1
	}
	e.StreakDay = day
	if e.Streak > e.BestStreak {
		e.BestStreak = e.Streak
	}
}

// streakNow is e's streak at height: it is broken once a whole day passes
// without a claim.
func streakNow(e *Explorer, height int64) int64 {
	if dayOf(height) > e.StreakDay+1 {
		return 0
	}
	return e.Streak
}

// streakLine tells an explorer where their streak stands.
func streakLine(e *Explorer, height int64) string {
	day := dayOf(height)
	s := streakNow(e, height)
	switch {
	case s == 0:
		return "No streak running: claim stars on " + itoa(streakBadgeDays) + " days in a row to earn the **Regular** badge."
	case s == 1 && e.StreakDay == day:
		return "🔥 **Streak started** with today's claim. Claim again tomorrow to make it 2 days in a row."
	case s == 1:
		return "🔥 You claimed yesterday: **claim a star today** to make it 2 days in a row. Today ends " + inAbout((day+1)*blocksPerDay-height) + "."
	case e.StreakDay == day:
		return "🔥 **" + plural(int(s), "day") + " in a row**: today's claim is in. Claim again tomorrow to make it " + itoa(s+1) + "."
	}
	return "🔥 **" + plural(int(s), "day") + " in a row**: claim a star today to keep it going. Today ends " + inAbout((day+1)*blocksPerDay-height) + "."
}

func hasBadge(e *Explorer, b int) bool { return e.Badges&(1<<uint(b)) != 0 }

func badgeCountOf(e *Explorer) int {
	k := 0
	for b := 0; b < badgeCount; b++ {
		if hasBadge(e, b) {
			k++
		}
	}
	return k
}

// ---- Star names ----

// A discoverer may give their star a name, once, made of two words from
// these lists. Set words rather than free text: names are on chain for
// good, so there is nothing offensive to write and nothing to moderate.
var adjectives = [64]string{
	"Amber", "Ancient", "Azure", "Bright", "Calm", "Clear", "Copper", "Crimson",
	"Crystal", "Deep", "Distant", "Dreaming", "Drifting", "Eastern", "Endless", "Evening",
	"Far", "First", "Frozen", "Gentle", "Golden", "Great", "Hidden", "High",
	"Hollow", "Iron", "Jade", "Kind", "Last", "Little", "Lonely", "Lucky",
	"Midnight", "Morning", "Northern", "Old", "Pale", "Patient", "Proud", "Quiet",
	"Rare", "Restless", "Rising", "Sapphire", "Scarlet", "Secret", "Shining", "Silent",
	"Silver", "Sleeping", "Southern", "Steady", "Swift", "Tender", "True", "Velvet",
	"Violet", "Wandering", "Warm", "Western", "Whispering", "Wild", "Winter", "Young",
}

var nouns = [64]string{
	"Anchor", "Arrow", "Beacon", "Bell", "Bridge", "Cedar", "Comet", "Compass",
	"Crown", "Dawn", "Dream", "Dusk", "Echo", "Ember", "Falcon", "Feather",
	"Flame", "Forest", "Fox", "Frost", "Garden", "Gate", "Guardian", "Harbor",
	"Haven", "Hearth", "Heron", "Island", "Lantern", "Lighthouse", "Lotus", "Mariner",
	"Meadow", "Mountain", "Ocean", "Opal", "Orchard", "Owl", "Pearl", "Pilgrim",
	"Rain", "River", "Rose", "Sentinel", "Shore", "Snow", "Song", "Spark",
	"Storm", "Summit", "Tide", "Tower", "Valley", "Voyager", "Wanderer", "Whale",
	"Whisper", "Willow", "Wind", "Wing", "Wish", "Wolf", "Harp", "Promise",
}

// word finds w in list, ignoring case, and returns it as listed.
func word(list []string, w string) (string, bool) {
	w = strings.TrimSpace(w)
	for _, v := range list {
		if strings.EqualFold(v, w) {
			return v, true
		}
	}
	return "", false
}

// NameStar gives the star at (x, y) a two-word name, such as "Quiet Harbor".
// Only the star's discoverer can name it, only once, and only with words
// from the lists on the naming page. Call it from your wallet.
func NameStar(cur realm, x, y int64, adjective, noun string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("stars are named by people: call NameStar from your wallet")
	}
	d := discoveryAt(x, y)
	if d == nil {
		panic("nobody has discovered the star at (" + itoa(x) + ", " + itoa(y) + ") yet: discover it first")
	}
	if d.By != prev.Address() {
		panic("only " + d.Name + "'s discoverer can name it")
	}
	if d.Nickname != "" {
		panic(d.Name + " is already named " + d.Nickname + ", for good")
	}
	a, ok := word(adjectives[:], adjective)
	if !ok {
		panic("the first word must come from the list on the naming page")
	}
	b, ok := word(nouns[:], noun)
	if !ok {
		panic("the second word must come from the list on the naming page")
	}
	d.Nickname = a + " " + b
	if e := explorerOf(d.By); e != nil {
		e.Badges |= 1 << badgeNamer
	}
	addNews(&Event{Height: runtime.ChainHeight(), By: d.By, Kind: newsNamed, X: x, Y: y, Name: d.Name, Arg: d.Nickname})
	chain.Emit("Named", "x", itoa(x), "y", itoa(y), "star", d.Name, "name", d.Nickname)
}

// StarNickname returns the name a discoverer gave the star at (x, y), or "".
// Other realms can use it to show the same name.
func StarNickname(x, y int64) string {
	if d := discoveryAt(x, y); d != nil {
		return d.Nickname
	}
	return ""
}

// ExplorerStats returns an explorer's points, number of discoveries and
// rank, for other realms to build on.
func ExplorerStats(a address) (points, count int64, rank string) {
	if e := explorerOf(a); e != nil {
		return e.Points, e.Count, rankNames[rankOf(e.Points)]
	}
	return 0, 0, rankNames[0]
}

// suggestion is the i-th suggested name for the star at (x, y).
func suggestion(x, y, i int64) (string, string) {
	v := cosmos.Noise(x, y, uint64(2000+i))
	return adjectives[v%64], nouns[(v>>8)%64]
}

func nameURL(x, y int64) string { return realmURL + ":name/" + itoa(x) + "/" + itoa(y) }

// renderName is the naming page of a star.
func renderName(x, y int64, query string) string {
	s, ok := cosmos.SystemAt(x, y)
	if !ok {
		return ""
	}
	out := "# Name " + s.Name + "\n\n"
	d := discoveryAt(x, y)
	if d == nil {
		return out + "Nobody has discovered " + s.Name + " yet. Discover it first, then come back to name it.\n\n" +
			button(claimURL(x, y), "Fly here and claim", "") + " " + button(systemURL(x, y), "Back to "+s.Name, "outline") + "\n"
	}
	if d.Nickname != "" {
		return out + "**" + s.Name + "** is named **" + d.Nickname + "**, by its discoverer " + explorerLink(d.By) + ". Names are for good.\n\n" +
			button(systemURL(x, y), "Back to "+s.Name, "outline") + "\n"
	}
	out += "Its discoverer, " + explorerLink(d.By) + ", may give " + s.Name + " a name of two words. "
	out += "**Only the discoverer can name it, and only once**: the name stays on chain for good and shows on the star, the leaderboard and postcards.\n\n"
	out += "## Pick a name\n\n"
	seed := int64(0)
	if v, ok := parseCoord(queryValue(query, "more")); ok && v > 0 {
		seed = v
	}
	out += "| Name | |\n|---|---|\n"
	for i := int64(0); i < 6; i++ {
		a, b := suggestion(x, y, seed*6+i)
		out += "| **" + a + " " + b + "** | [Name it this](" + realmURL + "$help&func=NameStar&x=" + itoa(x) + "&y=" + itoa(y) + "&adjective=" + a + "&noun=" + b + ") |\n"
	}
	out += "\n" + button(nameURL(x, y)+"?more="+itoa(seed+1), "More ideas", "outline") + " " +
		button(realmURL+"$help&func=NameStar&x="+itoa(x)+"&y="+itoa(y), "Choose my own words", "outline") + "\n\n"
	out += "<gno-details summary=\"All the words\">\n\n**First word:** " + strings.Join(adjectives[:], ", ") + "\n\n**Second word:** " + strings.Join(nouns[:], ", ") + "\n\n</gno-details>\n\n"
	out += "Press **Name it this**, check the words in the form, press **Execute** and approve in your wallet. Naming costs a little " + currentNetwork().coin() + ".\n"
	return out
}

// ---- Names of people ----

// who shows an address by its gno.land username when it has one ("@ana"),
// and shortened otherwise.
func who(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return "@" + u.Name()
	}
	return shortAddr(a)
}

// username is an address's gno.land username, or "".
func username(a address) string {
	if u := users.ResolveAddress(a); u != nil {
		return u.Name()
	}
	return ""
}

// inAbout says roughly how long a number of blocks takes: "in about 5 hours".
func inAbout(blocks int64) string {
	minutes := blocks * render.BlockTenths / 600
	switch {
	case minutes < 2:
		return "in a moment"
	case minutes < 90:
		return "in about " + itoa(minutes) + " minutes"
	}
	return "in about " + itoa((minutes+30)/60) + " hours"
}
