package cultivation

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
)

// Render returns markdown pages for the cultivation realm.
// Routes: "" (stage table + how breakthrough works), "player/<address>"
// (progress).
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Cultivation\n\n")
		b.WriteString("Sit, breathe, ascend. `Cultivate()` once every " +
			strconv.FormatInt(rules.CultivateCooldownBlocks, 10) + " blocks (+" +
			strconv.FormatInt(rules.CultivateXP, 10) + " XP, up to +" +
			strconv.FormatInt(rules.CultivateSpirit, 10) + " spirit — the reply reports what you actually gained). " +
			"`Breakthrough()` spends XP, spirit and a material to reach the next stage — " +
			"the roll is deterministic, so choose an auspicious hour. A failed breakthrough " +
			"costs only spirit and leaves +" + strconv.FormatInt(rules.BreakthroughInsightXP, 10) + " XP of insight.\n\n")
		b.WriteString("| Stage | XP | Spirit | Material | Chance |\n")
		b.WriteString("|---|---:|---:|---|---:|\n")
		for s := types.StageMortal; s <= types.StageAscendant; s++ {
			xp, spirit, matID, matAmt, chance := rules.StageReq(s)
			b.WriteString("| " + s.Name() + " | ")
			if s == types.StageAscendant {
				b.WriteString("— | — | — | peak |\n")
				continue
			}
			b.WriteString(strconv.FormatInt(xp, 10) + " | " + strconv.FormatInt(spirit, 10) + " | ")
			if matID == "" {
				b.WriteString("—")
			} else {
				b.WriteString(rules.MaterialName(matID) + " x" + strconv.FormatInt(matAmt, 10))
			}
			b.WriteString(" | " + strconv.Itoa(chance) + "% |\n")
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
		b.WriteString("# " + rules.SanitizeRender(p.Name) + " — Cultivation\n\n")
		b.WriteString("- Stage: **" + p.Stage.Name() + "**\n")
		b.WriteString("- XP: " + strconv.FormatInt(p.XP, 10) + "\n")
		b.WriteString("- Spirit: " + strconv.FormatInt(p.Spirit, 10) + "/" + strconv.FormatInt(p.MaxSpirit, 10) + "\n")
		b.WriteString("- Breakthroughs: " + strconv.FormatInt(p.Breakthroughs, 10) +
			" (failed: " + strconv.FormatInt(p.FailedBreakthroughs, 10) + ")\n")
		if p.Stage == types.StageAscendant {
			b.WriteString("\nYou stand at the peak. There is no higher stage.\n")
			return b.String()
		}
		xp, spirit, matID, matAmt, chance := rules.StageReq(p.Stage)
		b.WriteString("\n## Next breakthrough: " + (p.Stage + 1).Name() + "\n\n")
		b.WriteString("- XP needed: " + strconv.FormatInt(xp, 10) + " (you have " + strconv.FormatInt(p.XP, 10) + ")\n")
		b.WriteString("- Spirit needed: " + strconv.FormatInt(spirit, 10) + " (you have " + strconv.FormatInt(p.Spirit, 10) + ")\n")
		if matID == "" {
			b.WriteString("- Material: none\n")
		} else {
			b.WriteString("- Material: " + rules.MaterialName(matID) + " x" + strconv.FormatInt(matAmt, 10) +
				" (you have " + strconv.FormatInt(players.GetMaterial(addr, matID), 10) + ")\n")
		}
		b.WriteString("- Success chance: " + strconv.Itoa(chance) + "%\n")
		// UP-09: readiness, not just history. One ChainHeight read;
		// readyAt is the first height Cultivate() no longer panics on.
		now := runtime.ChainHeight()
		if last, ok := lastCultivate[addr]; ok {
			if now-last >= rules.CultivateCooldownBlocks {
				b.WriteString("\nCultivate: ready now — meditate with `Cultivate()`.\n")
			} else {
				readyAt := last + rules.CultivateCooldownBlocks
				b.WriteString("\nCultivate: ready in " + strconv.FormatInt(readyAt-now, 10) +
					" blocks (height " + strconv.FormatInt(readyAt, 10) + ").\n")
			}
		} else {
			b.WriteString("\nCultivate: ready now — you have never cultivated.\n")
		}
		return b.String()
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home) or `player/<address>`.\n"
}
