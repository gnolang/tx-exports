package crafting

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
)

// Render returns markdown pages for the crafting realm.
// Routes: "" (recipe list + totals), "player/<address>" (that player's
// craft count and crafted/owned artifacts).
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Crafting\n\n")
		b.WriteString("The forge turns gathered materials into living artifacts. " +
			"Crafting consumes the recipe's materials and mints one artifact, " +
			"recording you as its crafter.\n\n")
		b.WriteString("- Artifacts crafted (all cultivators): " + strconv.FormatInt(TotalCrafted(), 10) + "\n\n")
		b.WriteString("## Recipes\n\n")
		for _, r := range ListRecipes() {
			b.WriteString("### " + r.Name + " (`" + r.ID + "`)\n\n")
			b.WriteString("- Result: **" + r.ResultName + "** — " +
				types.RarityName(r.ResultRarity) + " " + r.ResultCategory + "\n")
			b.WriteString("- Materials: " + formatMats(r) + "\n")
			b.WriteString("- Material origin: " + r.MaterialOrigin + "\n\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		owned := artifacts.ListByOwner(addr)
		var b strings.Builder
		b.WriteString("# Crafting of `" + rules.SanitizeRender(parts[1]) + "`\n\n")
		b.WriteString("- Artifacts crafted: " + strconv.FormatInt(CraftCount(addr), 10) + "\n")
		b.WriteString("- Artifacts owned: " + strconv.Itoa(len(owned)) + "\n")
		crafted := 0
		for _, a := range owned {
			if a.CraftedBy == addr {
				crafted++
			}
		}
		b.WriteString("- Crafted artifacts still owned: " + strconv.Itoa(crafted) + "\n")
		if len(owned) == 0 {
			b.WriteString("\nNo artifacts yet. Gather materials and forge your first.\n")
			return b.String()
		}
		b.WriteString("\n")
		for _, a := range owned {
			b.WriteString("- #" + strconv.FormatInt(a.ID, 10) + " **" + a.Name + "** — " +
				a.Category)
			if a.CraftedBy == addr {
				b.WriteString(" (crafted by you)")
			}
			b.WriteString("\n")
		}
		return b.String()
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home) or `player/<address>`.\n"
}

// formatMats renders a recipe's material list as "3x iron_ore" /
// "2x spirit_herb + 1x spirit_stone".
func formatMats(r types.Recipe) string {
	mats := ""
	for _, m := range r.Mats {
		if m.ID == "" {
			continue
		}
		if mats != "" {
			mats += " + "
		}
		mats += strconv.FormatInt(m.Amt, 10) + "x " + m.ID
	}
	return mats
}
