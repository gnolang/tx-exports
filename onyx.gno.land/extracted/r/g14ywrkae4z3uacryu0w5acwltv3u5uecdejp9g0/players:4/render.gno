package players

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
)

// Render returns markdown pages for the players realm.
// Routes: "" (home), "player/<address>" (profile), "leaderboard".
func Render(path string) string {
	if path == "" {
		return "# RealmCraft — Players\n\n" +
			"The First Ascendant keeps one character per soul. " +
			"Call `CreateCharacter(name)` to begin as a Mortal.\n\n" +
			"- Characters registered: " + strconv.FormatInt(total, 10) + "\n" +
			"- Routes: `/player/<address>` for a profile, `/leaderboard` for the top cultivators.\n"
	}
	if path == "leaderboard" {
		top, total := TopPlayers(0, 10)
		var b strings.Builder
		b.WriteString("# Leaderboard — Top Cultivators\n\n")
		b.WriteString("Showing " + strconv.Itoa(len(top)) + " of " + strconv.FormatInt(total, 10) + " cultivators.\n\n")
		if len(top) == 0 {
			b.WriteString("No cultivators yet. The mountain waits.\n")
			return b.String()
		}
		for i, p := range top {
			b.WriteString(strconv.Itoa(i+1) + ". **" + rules.SanitizeRender(p.Name) + "** — " +
				p.Stage.Name() + " — " + strconv.FormatInt(p.XP, 10) + " XP\n")
		}
		if total > 10 {
			b.WriteString("\nNext page: `TopPlayers(10, 10)`.\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		if !HasPlayer(addr) {
			return "# Unknown cultivator\n\nNo character exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		p := GetPlayer(addr)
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
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `player/<address>`, or `leaderboard`.\n"
}
