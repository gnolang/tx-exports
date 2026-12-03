// Package well is the sample realm for Headcount: a wishing well where
// every toss is counted. It is the smallest real use of Headcount, and
// a way to see yourself appear on the board.
package well

import (
	"strconv"
	"strings"

	"gno.land/r/nym-headcount001/headcount"
)

var (
	coins int64
	self  string // this realm's path, for links
)

func init(cur realm) {
	self = cur.PkgPath()
}

// Toss drops a coin in the well. No real coin moves: the coin is a
// number, and the point is to be counted.
func Toss(cur realm) {
	headcount.Tag(cross(cur), "toss")
	coins++
}

// Peek looks into the well and returns the number of coins in it.
// Looking is counted too, under its own label.
func Peek(cur realm) int64 {
	headcount.Tag(cross(cur), "peek")
	return coins
}

// Coins returns the number of coins in the well, without being counted.
func Coins() int64 {
	return coins
}

func Render(_ string) string {
	short := strings.TrimPrefix(self, "gno.land")
	hc := strings.TrimSuffix(short, "/well") + "/headcount"
	people := headcount.Users(self)
	back := headcount.Returning(self)

	var b strings.Builder
	b.WriteString("# The wishing well\n\n")
	b.WriteString("A small realm that uses [Headcount](" + hc + "/board). ")
	b.WriteString("Every call to `Toss` or `Peek` is counted, with one line of code:\n\n")
	b.WriteString("```go\nheadcount.Tag(cross(cur), \"toss\")\n```\n\n")
	b.WriteString("**" + plural(coins, "coin") + "** " + isAre(coins) + " in the well, from **" +
		plural(people, "person") + "**. " + strconv.FormatInt(back, 10) + " came back on another day.\n\n")
	b.WriteString("<gno-button href=\"" + short + "$help&func=Toss\" label=\"Toss a coin\" />\n")
	b.WriteString("<gno-button href=\"" + hc + "/board:" + strings.TrimPrefix(self, "gno.land/") + "\" label=\"See who tossed one\" variant=\"outline\" />\n\n")
	b.WriteString("> [!NOTE]\n")
	b.WriteString("> Some of the people counted here are test wallets run by the author of Headcount, so that the charts have real days to show. ")
	b.WriteString("Toss a coin from your own wallet and you are counted like everyone else.\n")
	return b.String()
}

func plural(n int64, one string) string {
	s := strconv.FormatInt(n, 10) + " " + one
	if n == 1 {
		return s
	}
	if one == "person" {
		return strconv.FormatInt(n, 10) + " people"
	}
	return s + "s"
}

func isAre(n int64) string {
	if n == 1 {
		return "is"
	}
	return "are"
}
