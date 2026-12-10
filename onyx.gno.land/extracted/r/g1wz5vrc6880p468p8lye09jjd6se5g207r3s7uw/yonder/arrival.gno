package yonder

import (
	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
)

// Arrival finds: what an explorer finds on landing at a star they claim.
// The find depends on the star, the explorer and the block they land on, so
// nobody can see it on the star's page beforehand: every claim is a small
// "what did I get?" moment. Most claims find nothing but starlight; one in
// 125 finds an alien relic, worth more than a blue giant.
//
// Known limit, kept on purpose: this is not secret randomness. A transaction
// applies all or nothing, so a player with their own realm could pair the
// claim with a call that fails unless the find is good, and try again for the
// price of the gas fee. A find fixed per star and explorer would stop that,
// but anyone could then read it from this code before claiming. For game
// points on a testnet, the surprise is worth more.

const (
	foundNothing = iota
	foundBeacon
	foundComet
	foundProbe
	foundDerelict
	foundRelic
	foundKinds
)

var (
	// foundOdds are cumulative, per 1000 claims.
	foundOdds   = [foundKinds]uint64{560, 760, 890, 960, 992, 1000}
	foundPoints = [foundKinds]int64{0, 2, 5, 10, 25, 60}
	foundNames  = [foundKinds]string{"", "a signal beacon", "a frozen comet core", "an ancient probe", "a derelict starship", "an alien relic"}
	foundIcons  = [foundKinds]string{"", "📡", "☄️", "🛰️", "🛸", "🔮"}
	foundLines  = [foundKinds]string{
		"nothing but starlight",
		"a signal beacon, still blinking its maker's call sign",
		"a frozen comet core, full of ice older than the star",
		"an ancient probe, launched before your world had names",
		"a derelict starship, drifting with its lights still on",
		"an alien relic that hums when you hold it",
	}
)

// arrivalFind rolls what an explorer finds landing at (x, y) at a block.
func arrivalFind(x, y, height int64, by address) int {
	salt := int64(0)
	for _, c := range by.String() {
		salt = salt*31 + int64(c)
	}
	roll := cosmos.Noise(x^salt, y, uint64(height)) % 1000
	for k := foundNothing; k < foundKinds; k++ {
		if roll < foundOdds[k] {
			return k
		}
	}
	return foundNothing
}

// foundText is a find for lists: "🛰️ an ancient probe (+10)", or "".
func foundText(k int) string {
	if k == foundNothing {
		return ""
	}
	return foundIcons[k] + " " + foundNames[k] + " (+" + itoa(foundPoints[k]) + ")"
}

// foundOddsTable lists what can be found, for the guide.
func foundOddsTable() string {
	out := "| Find | Bonus | Chance |\n|---|---|---|\n"
	prev := foundOdds[foundNothing]
	for k := foundBeacon; k < foundKinds; k++ {
		out += "| " + foundIcons[k] + " " + capitalise(foundNames[k]) + " | +" + itoa(foundPoints[k]) + " | " + perThousand(foundOdds[k]-prev) + " |\n"
		prev = foundOdds[k]
	}
	return out + "\n"
}

// perThousand writes a chance out of 1000 as a percentage: 200 -> "20%".
func perThousand(v uint64) string {
	if v%10 == 0 {
		return itoa(int64(v/10)) + "%"
	}
	return fixed(int64(v), 1) + "%"
}
