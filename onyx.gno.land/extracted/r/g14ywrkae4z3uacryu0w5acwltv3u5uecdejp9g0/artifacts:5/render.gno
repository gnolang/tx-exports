package artifacts

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

// Render returns markdown pages for the artifacts realm.
// Routes: "" (home: count + first page), "catalog/<offset>" (one page of
// 50), "artifacts/<id>" (detail with provenance), "player/<address>"
// (that player's artifacts, first page of 50),
// "player/<address>/<offset>" (one page of 50).
func Render(path string) string {
	if path == "" {
		return renderCatalogPage(0)
	}
	parts := strings.Split(path, "/")
	// "catalog/<offset>" — one page (50) of the artifact catalog (UP-10:
	// the old home showed only the first 50 with a function-call hint
	// and no route to follow it from the page).
	if len(parts) == 2 && parts[0] == "catalog" {
		off, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || off < 0 {
			return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `catalog/<offset>`, `artifacts/<id>`, or `player/<address>`.\n"
		}
		return renderCatalogPage(off)
	}
	if len(parts) == 2 && parts[0] == "artifacts" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 1 {
			return "# Unknown artifact\n\nNo artifact exists with ID `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		a, ok := GetArtifact(int64(id))
		if !ok {
			return "# Unknown artifact\n\nNo artifact exists with ID `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		var b strings.Builder
		b.WriteString("# " + a.Name + "\n\n")
		b.WriteString("- ID: #" + strconv.FormatInt(a.ID, 10) + "\n")
		b.WriteString("- Rarity: **" + types.RarityName(a.Rarity) + "**\n")
		b.WriteString("- Category: " + a.Category + "\n")
		b.WriteString("- Power: " + strconv.FormatInt(a.Power, 10) + "\n")
		b.WriteString("- Defense: " + strconv.FormatInt(a.Defense, 10) + "\n")
		b.WriteString("- Spirit Bonus: " + strconv.FormatInt(a.SpiritBonus, 10) + "\n")
		b.WriteString("- Owner: `" + rules.SanitizeRender(a.Owner.String()) + "`\n")
		if a.Equipped {
			b.WriteString("- Status: **equipped**\n")
		} else {
			b.WriteString("- Status: unequipped\n")
		}
		b.WriteString("- Forged at height: " + strconv.FormatInt(a.CreatedHeight, 10) + "\n")
		b.WriteString("\n## Provenance\n\n")
		b.WriteString("- Origin realm: `" + a.OriginRealm + "`\n")
		b.WriteString("- Crafted by: `" + rules.SanitizeRender(a.CraftedBy.String()) + "`\n")
		b.WriteString("- Material origin: " + a.MaterialOrigin + "\n")
		b.WriteString("- Craft history: " + a.CraftHistory + "\n")
		return b.String()
	}
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		return renderOwnerPage(addr, 0)
	}
	// "player/<address>/<offset>" — one page (50) of an owner's
	// artifacts (UP-10).
	if len(parts) == 3 && parts[0] == "player" {
		addr := address(parts[1])
		off, err := strconv.ParseInt(parts[2], 10, 64)
		if err != nil || off < 0 {
			return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `catalog/<offset>`, `artifacts/<id>`, or `player/<address>`.\n"
		}
		return renderOwnerPage(addr, off)
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `catalog/<offset>`, `artifacts/<id>`, or `player/<address>`.\n"
}

// renderCatalogPage returns one page (50) of the artifact catalog in ID
// order. An offset past the end is an empty page with the total, not an
// error — and it says so, instead of the empty-collection text (UP-10).
func renderCatalogPage(offset int64) string {
	var b strings.Builder
	b.WriteString("# RealmCraft — Artifacts\n\n")
	b.WriteString("Living artifacts, forged only by the crafting realm. " +
		"Each one records its origin realm, its crafter, its crafting " +
		"history and the origin of its materials.\n\n")
	b.WriteString("- Artifacts forged: " + strconv.FormatInt(TotalArtifacts(), 10) + "\n")
	page, total := ListArtifacts(offset, 50)
	b.WriteString("- Showing " + strconv.Itoa(len(page)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n")
	if len(page) == 0 {
		if total == 0 {
			b.WriteString("\nNo artifacts yet. The forge waits.\n")
		} else {
			b.WriteString("\nNo artifacts on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " artifacts. First page: `catalog`.\n")
		}
		return b.String()
	}
	b.WriteString("\n")
	for _, a := range page {
		b.WriteString("- #" + strconv.FormatInt(a.ID, 10) + " **" + a.Name + "** — " +
			types.RarityName(a.Rarity) + " " + a.Category +
			" — owner `" + rules.SanitizeRender(a.Owner.String()) + "`")
		if a.Equipped {
			b.WriteString(" (equipped)")
		}
		b.WriteString("\n")
	}
	if offset > 0 {
		prev := offset - 50
		if prev < 0 {
			prev = 0
		}
		b.WriteString("\nPrevious page: `catalog/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(page)) < total {
		b.WriteString("\nNext page: `catalog/" + strconv.FormatInt(offset+50, 10) + "`.\n")
	}
	return b.String()
}

// renderOwnerPage returns one page (50) of an owner's artifacts in ID
// order, with the owner's equipped count and crafted flag. An offset
// past the end is an empty page with the total, not an error (UP-10).
func renderOwnerPage(addr address, offset int64) string {
	list, total := ListByOwnerPaged(addr, offset, 50)
	var b strings.Builder
	b.WriteString("# Artifacts of `" + rules.SanitizeRender(addr.String()) + "`\n\n")
	b.WriteString("- Artifacts owned: " + strconv.FormatInt(total, 10) + "\n")
	b.WriteString("- Showing " + strconv.Itoa(len(list)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n")
	b.WriteString("- Equipped: " + strconv.Itoa(CountEquipped(addr)) + "\n")
	b.WriteString("- Has crafted: ")
	if PlayerHasCrafted(addr) {
		b.WriteString("yes\n")
	} else {
		b.WriteString("no\n")
	}
	if len(list) == 0 {
		if total == 0 {
			b.WriteString("\nNo artifacts yet.\n")
		} else {
			b.WriteString("\nNo artifacts on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " artifacts. First page: `player/" +
				rules.SanitizeRender(addr.String()) + "`.\n")
		}
		return b.String()
	}
	b.WriteString("\n")
	for _, a := range list {
		b.WriteString("- #" + strconv.FormatInt(a.ID, 10) + " **" + a.Name + "** — " +
			types.RarityName(a.Rarity) + " " + a.Category)
		if a.Equipped {
			b.WriteString(" (equipped)")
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
	if offset+int64(len(list)) < total {
		b.WriteString("\nNext page: `player/" + rules.SanitizeRender(addr.String()) + "/" + strconv.FormatInt(offset+50, 10) + "`.\n")
	}
	return b.String()
}
