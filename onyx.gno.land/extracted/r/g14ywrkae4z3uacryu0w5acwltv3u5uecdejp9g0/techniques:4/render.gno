package techniques

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

// Render returns markdown pages for the techniques realm.
// Routes: "" (library table), "player/<address>" (learned list).
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Techniques\n\n")
		b.WriteString("The library of the mountain. `LearnTechnique(id)` spends spirit to learn " +
			"a technique or raise it a level; sect-bound arts are bestowed by a sect elder.\n\n")
		b.WriteString("| Technique | Stage | Energy | Prereq | Max | Sect |\n")
		b.WriteString("|---|---:|---:|---|---:|---|\n")
		for _, t := range rules.Techniques() {
			b.WriteString("| " + t.Name + " (`" + t.ID + "`) | " + t.MinStage.Name() + " | " +
				strconv.FormatInt(t.EnergyCost, 10) + " | ")
			if t.Prereq == "" {
				b.WriteString("—")
			} else if pre, ok := rules.GetTechnique(t.Prereq); ok {
				b.WriteString(pre.Name)
			} else {
				b.WriteString(t.Prereq)
			}
			b.WriteString(" | " + strconv.Itoa(t.MaxLevel) + " | ")
			if t.OriginRealm == types.RealmSects {
				b.WriteString("sect-bound")
			} else {
				b.WriteString("open")
			}
			b.WriteString(" |\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		if !players.HasPlayer(addr) {
			return "# Unknown cultivator\n\nNo character exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		p := players.GetPlayer(addr)
		var b strings.Builder
		b.WriteString("# " + rules.SanitizeRender(p.Name) + " — Techniques\n\n")
		mine := LearnedList(addr)
		if len(mine) == 0 {
			// UP-21: the empty state links to the library (the
			// techniques realm home lists every technique).
			b.WriteString("No techniques learned yet. The library waits — open the techniques realm home to browse every technique.\n")
			return b.String()
		}
		for _, t := range rules.Techniques() {
			if lvl, ok := mine[t.ID]; ok {
				// UP-21: ID + energy cost + the level-up command
				// (only while below max level).
				b.WriteString("- **" + t.Name + "** (`" + t.ID + "`) — level " + strconv.Itoa(lvl) + "/" + strconv.Itoa(t.MaxLevel) +
					" — " + strconv.FormatInt(t.EnergyCost, 10) + " spirit per level")
				if lvl < t.MaxLevel {
					b.WriteString(" — level up with `LearnTechnique(\"" + t.ID + "\")`")
				} else {
					b.WriteString(" — max level")
				}
				b.WriteString("\n")
			}
		}
		return b.String()
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home) or `player/<address>`.\n"
}
