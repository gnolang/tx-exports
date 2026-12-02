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
// craft count and crafted/owned artifacts, first page of 50),
// "player/<address>/<offset>" (one page of 50).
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
		return renderPlayerPage(addr, 0)
	}
	// "player/<address>/<offset>" — one page (50) of an owner's
	// artifacts (UP-10: the old page listed ALL owned artifacts).
	if len(parts) == 3 && parts[0] == "player" {
		addr := address(parts[1])
		off, err := strconv.ParseInt(parts[2], 10, 64)
		if err != nil || off < 0 {
			return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home) or `player/<address>`.\n"
		}
		return renderPlayerPage(addr, off)
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home) or `player/<address>`.\n"
}

// renderPlayerPage returns one page (50) of an owner's artifacts in ID
// order, with the owner's craft count and crafted-still-owned count.
// The counts are global (not page-scoped): CraftCount is O(1) and
// CountOwnedCraftedBy scans only the owner's ID slice (UP-10). An
// offset past the end is an empty page with the total, not an error.
func renderPlayerPage(addr address, offset int64) string {
	owned, total := artifacts.ListByOwnerPaged(addr, offset, 50)
	var b strings.Builder
	b.WriteString("# Crafting of `" + rules.SanitizeRender(addr.String()) + "`\n\n")
	b.WriteString("- Artifacts crafted: " + strconv.FormatInt(CraftCount(addr), 10) + "\n")
	b.WriteString("- Artifacts owned: " + strconv.FormatInt(total, 10) + "\n")
	b.WriteString("- Showing " + strconv.Itoa(len(owned)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n")
	b.WriteString("- Crafted artifacts still owned: " + strconv.Itoa(artifacts.CountOwnedCraftedBy(addr)) + "\n")
	if len(owned) == 0 {
		if total == 0 {
			b.WriteString("\nNo artifacts yet. Gather materials and forge your first.\n")
		} else {
			b.WriteString("\nNo artifacts on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " artifacts. First page: `player/" +
				rules.SanitizeRender(addr.String()) + "`.\n")
		}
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
	if offset > 0 {
		prev := offset - 50
		if prev < 0 {
			prev = 0
		}
		b.WriteString("\nPrevious page: `player/" + rules.SanitizeRender(addr.String()) + "/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(owned)) < total {
		b.WriteString("\nNext page: `player/" + rules.SanitizeRender(addr.String()) + "/" + strconv.FormatInt(offset+50, 10) + "`.\n")
	}
	return b.String()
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
