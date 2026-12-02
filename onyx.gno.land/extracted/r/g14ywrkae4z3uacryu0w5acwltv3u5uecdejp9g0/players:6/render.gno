package players

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
)

// Render returns markdown pages for the players realm.
// Routes: "" (home), "player/<address>" (profile), "leaderboard",
// "leaderboard/<offset>" (one page of 10, with Previous/Next links).
func Render(path string) string {
	if path == "" {
		return "# RealmCraft — Players\n\n" +
			"The First Ascendant keeps one character per soul. " +
			"Call `CreateCharacter(name)` to begin as a Mortal.\n\n" +
			"- Characters registered: " + strconv.FormatInt(total, 10) + "\n" +
			"- Routes: `/player/<address>` for a profile, `/leaderboard` (or `/leaderboard/<offset>`) for the top cultivators.\n"
	}
	if path == "leaderboard" {
		return renderLeaderboardPage(0)
	}
	parts := strings.Split(path, "/")
	// "leaderboard/<offset>" — one page of 10 starting at that offset.
	if len(parts) == 2 && parts[0] == "leaderboard" {
		off, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || off < 0 {
			return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `player/<address>`, or `leaderboard`.\n"
		}
		return renderLeaderboardPage(off)
	}
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		// UP-23: one direct map read instead of HasPlayer + GetPlayer
		// (two lookups).
		p, ok := players[addr]
		if !ok {
			return "# Unknown cultivator\n\nNo character exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		var b strings.Builder
		b.WriteString("# " + rules.SanitizeRender(p.Name) + "\n\n")
		b.WriteString("- Stage: **" + p.Stage.Name() + "**\n")
		b.WriteString("- XP: " + strconv.FormatInt(p.XP, 10) + "\n")
		b.WriteString("- HP: " + strconv.FormatInt(p.HP, 10) + "/" + strconv.FormatInt(p.MaxHP, 10) + "\n")
		b.WriteString("- Spirit: " + strconv.FormatInt(p.Spirit, 10) + "/" + strconv.FormatInt(p.MaxSpirit, 10) + "\n")
		b.WriteString("- Reputation: " + strconv.FormatInt(p.Reputation, 10) + "\n")
		if p.SectID != 0 {
			b.WriteString("- Sect: #" + strconv.FormatInt(p.SectID, 10) + "\n")
		} else {
			b.WriteString("- Sect: none\n")
		}
		b.WriteString("- Breakthroughs: " + strconv.FormatInt(p.Breakthroughs, 10) +
			" (failed: " + strconv.FormatInt(p.FailedBreakthroughs, 10) + ")\n")
		b.WriteString("- Materials: ")
		first := true
		for _, id := range []string{"spirit_herb", "iron_ore", "spirit_stone", "beast_core", "moon_petal", "ancient_shard"} {
			amt := GetMaterial(addr, id)
			if amt > 0 {
				if !first {
					b.WriteString(", ")
				}
				b.WriteString(rules.MaterialName(id) + " x" + strconv.FormatInt(amt, 10))
				first = false
			}
		}
		if first {
			b.WriteString("none")
		}
		b.WriteString("\n")
		return b.String()
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `player/<address>`, or `leaderboard/<offset>`.\n"
}

// renderLeaderboardPage returns one page (10) of the XP leaderboard:
// TopPlayers(offset, 10) plus the total, so callers can page through it.
// Ranks are absolute (offset + position). An offset past the end returns
// an empty page and the total, not an error — and it says so, instead of
// the empty-collection text (UP-10: the old page showed only the first 10
// with a `TopPlayers(10, 10)` function-call hint and no way to follow it
// from the page itself).
func renderLeaderboardPage(offset int64) string {
	top, total := TopPlayers(offset, 10)
	var b strings.Builder
	b.WriteString("# Leaderboard — Top Cultivators\n\n")
	b.WriteString("Showing " + strconv.Itoa(len(top)) + " of " + strconv.FormatInt(total, 10) + " cultivators.\n\n")
	if len(top) == 0 {
		if total == 0 {
			b.WriteString("No cultivators yet. The mountain waits.\n")
		} else {
			b.WriteString("No cultivators on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " cultivators. First page: `leaderboard`.\n")
		}
		return b.String()
	}
	for i, p := range top {
		b.WriteString(strconv.Itoa(int(offset)+i+1) + ". **" + rules.SanitizeRender(p.Name) + "** — " +
			p.Stage.Name() + " — " + strconv.FormatInt(p.XP, 10) + " XP\n")
	}
	if offset > 0 {
		prev := offset - 10
		if prev < 0 {
			prev = 0
		}
		b.WriteString("\nPrevious page: `leaderboard/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(top)) < total {
		b.WriteString("\nNext page: `leaderboard/" + strconv.FormatInt(offset+10, 10) + "`.\n")
	}
	return b.String()
}
