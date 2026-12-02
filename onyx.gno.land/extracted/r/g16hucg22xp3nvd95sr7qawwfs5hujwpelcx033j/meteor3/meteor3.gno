// Meteor Rush board (display realm, Onyx testnet).
//
// Read-only markdown view over the Meteor Rush leaderboard realm
// (gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/meteor2).
// This realm holds no funds and no scores of its own: every number
// below is read live from meteor2 through its exported getters
// (GetTop, GetDaily, Owns, ContinueCredits).
//
// Honest limit, same as meteor2: scores are client-reported. A
// signed tx proves who submitted, not that the run happened. This
// board is a public scoreboard, not a verified result.
//
// Prices below (Raven 50 GNOT, Zero 100 GNOT, continue 10 GNOT,
// Astra free) are the constants deployed in meteor2, not live
// reads: meteor2 exposes no price getter.
package meteor3

import (
	"strconv"
	"strings"

	"gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/meteor2"
)

// Render prints the board as markdown.
//   ""                         all-time top 10 + how to play
//   "daily/METEOR-YYYY-MM-DD"  that day's top 10
//   "player/<address>"         characters owned + continue credits
//   "help"                     this list
func Render(path string) string {
	if path == "" {
		return renderTop()
	}
	if path == "help" {
		return "# Meteor Rush\n\nPaths:\n  (empty) all-time top 10\n  daily/METEOR-YYYY-MM-DD that day's top 10\n  player/<address> characters owned + continue credits\n  help this list\n"
	}
	if strings.HasPrefix(path, "daily/") {
		return renderDaily(path[len("daily/"):])
	}
	if strings.HasPrefix(path, "player/") {
		return renderPlayer(path[len("player/"):])
	}
	return "# Meteor Rush\n\nUnknown path. Try `help`.\n"
}

func renderTop() string {
	out := "# Meteor Rush\n\n"
	out += "Anime survival shooter on Gno.land. Pilot one of three anime pilots through a meteor storm. Shooting is automatic, so the game is all about where you stand. Dodge the rocks, grab power-ups, level up, beat the boss, and climb the leaderboard. One run lasts a few minutes.\n\n"
	out += "## How it works\n\n"
	out += "- Meteors come from the right, faster and denser the longer you survive.\n"
	out += "- Killing meteors earns XP. Level up and pick one of three upgrades.\n"
	out += "- A boss shows up after a minute and keeps coming back.\n"
	out += "- Your score is your survival time plus what you smash. Only your best score is kept on each board.\n"
	out += "- If you die, you can keep the same run going for 10 GNOT, same level, full health.\n"
	out += "- Daily challenge: one seeded meteor pattern per day, same for everyone. See `daily/METEOR-YYYY-MM-DD` below.\n\n"
	out += "## Characters\n\n"
	out += "| Character | Cost |\n| --- | --- |\n| Astra | free |\n| Raven | 50 GNOT |\n| Zero | 100 GNOT |\n\n"
	out += "## Leaderboard (all-time top 10)\n\n"
	top := meteor2.GetTop()
	if len(top) == 0 {
		out += "No runs yet. Be the first.\n"
	} else {
		out += "| Rank | Player | Score | Character |\n| --- | --- | --- | --- |\n"
		for i, e := range top {
			out += "| " + strconv.Itoa(i+1) + " | " + e.Player + " | " + strconv.Itoa(e.Score) + " | " + e.Character + " |\n"
		}
	}
	out += "\n## Daily board\n\n"
	out += "Visit `daily/METEOR-YYYY-MM-DD` for that day's top 10.\n\n"
	out += "## Play\n\n"
	out += "Play at https://meteor-rush-eight.vercel.app\n"
	return out
}

func renderDaily(dayID string) string {
	if !validDayID(dayID) {
		return "# Meteor Rush\n\nBad day id, use METEOR-YYYY-MM-DD.\n"
	}
	out := "# Meteor Rush\n\n"
	out += "## Daily board " + dayID + "\n\n"
	board := meteor2.GetDaily(dayID)
	if len(board) == 0 {
		out += "No runs yet for this day. Be the first.\n"
		return out
	}
	out += "| Rank | Player | Score | Character |\n| --- | --- | --- | --- |\n"
	for i, e := range board {
		out += "| " + strconv.Itoa(i+1) + " | " + e.Player + " | " + strconv.Itoa(e.Score) + " | " + e.Character + " |\n"
	}
	return out
}

func renderPlayer(addr string) string {
	if addr == "" {
		return "# Meteor Rush\n\nBad player path, use player/<address>.\n"
	}
	out := "# Meteor Rush\n\n"
	out += "## Player " + addr + "\n\n"
	out += "| Character | Owned |\n| --- | --- |\n"
	for _, c := range []string{"astra", "raven", "zero"} {
		owned := "no"
		if meteor2.Owns(addr, c) {
			owned = "yes"
		}
		out += "| " + c + " | " + owned + " |\n"
	}
	out += "\nContinue credits: " + strconv.Itoa(meteor2.ContinueCredits(addr)) + "\n"
	return out
}

// validDayID mirrors meteor2: "" or "METEOR-YYYY-MM-DD".
func validDayID(d string) bool {
	if len(d) != 17 || !strings.HasPrefix(d, "METEOR-") {
		return false
	}
	for i, c := range d[7:] {
		if i == 4 || i == 7 {
			if c != '-' {
				return false
			}
		} else if c < '0' || c > '9' {
			return false
		}
	}
	return true
}
