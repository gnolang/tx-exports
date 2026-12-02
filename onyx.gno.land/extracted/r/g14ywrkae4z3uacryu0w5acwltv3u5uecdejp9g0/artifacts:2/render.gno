package artifacts

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
)

// Render returns markdown pages for the artifacts realm.
// Routes: "" (home: count + list), "artifacts/<id>" (detail with
// provenance), "player/<address>" (that player's artifacts).
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Artifacts\n\n")
		b.WriteString("Living artifacts, forged only by the crafting realm. " +
			"Each one records its origin realm, its crafter, its crafting " +
			"history and the origin of its materials.\n\n")
		b.WriteString("- Artifacts forged: " + strconv.FormatInt(TotalArtifacts(), 10) + "\n")
		if TotalArtifacts() == 0 {
			b.WriteString("\nNo artifacts yet. The forge waits.\n")
			return b.String()
		}
		page, total := ListArtifacts(0, 50)
		b.WriteString("- Showing " + strconv.Itoa(len(page)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n")
		if total > 50 {
			b.WriteString("- Next page: `ListArtifacts(50, 50)`.\n")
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
		return b.String()
	}
	parts := strings.Split(path, "/")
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
		list, total := ListByOwnerPaged(addr, 0, 50)
		var b strings.Builder
		b.WriteString("# Artifacts of `" + rules.SanitizeRender(parts[1]) + "`\n\n")
		b.WriteString("- Artifacts owned: " + strconv.FormatInt(total, 10) + "\n")
		b.WriteString("- Showing " + strconv.Itoa(len(list)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n")
		if total > 50 {
			b.WriteString("- Next page: `ListByOwnerPaged(<address>, 50, 50)`.\n")
		}
		b.WriteString("- Equipped: " + strconv.Itoa(CountEquipped(addr)) + "\n")
		b.WriteString("- Has crafted: ")
		if PlayerHasCrafted(addr) {
			b.WriteString("yes\n")
		} else {
			b.WriteString("no\n")
		}
		if len(list) == 0 {
			b.WriteString("\nNo artifacts yet.\n")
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
		return b.String()
	}
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `artifacts/<id>`, or `player/<address>`.\n"
}
