package world

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/types"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/quests"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/sects"
	"gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/techniques"
)

// materialIDs is the fixed display order for material inventories.
var materialIDs = []string{
	"spirit_herb", "iron_ore", "spirit_stone",
	"beast_core", "moon_petal", "ancient_shard",
}

// Render returns markdown pages for the world realm. It is an aggregator:
// it reads other realms through their READ functions only and never
// mutates state.
//
// Routes:
// "" — world home; "player" — help; "player/<addr>" — dashboard;
// "player/<addr>/inventory", ".../techniques", ".../cultivation";
// "player/<addr>/inventory/<offset>" — one page (10) of the inventory's
// artifact section; "world" / "world/locations" — locations;
// "world/quests" — quests; "artifacts" — artifact totals;
// "sects" — sect list; "sects/<offset>" — one page (50) of the list;
// "leaderboard" — top 10 cultivators; "leaderboard/<offset>" — the page
// of 10 starting at that offset, with the total; anything else — unknown path.
func Render(path string) string {
	switch path {
	case "":
		return renderHome()
	case "player":
		return "# Find a cultivator\n\nAppend an address: `/player/<address>`.\n"
	case "world", "world/locations":
		return renderLocations()
	case "world/quests":
		return renderQuests()
	case "artifacts":
		return renderArtifacts()
	case "sects":
		return renderSects()
	case "leaderboard":
		return renderLeaderboard()
	}
	parts := strings.Split(path, "/")
	if len(parts) >= 2 && parts[0] == "player" {
		addr := address(parts[1])
		if !players.HasPlayer(addr) {
			return "# Unknown cultivator\n\nNo character exists for `" + rules.SanitizeRender(parts[1]) + "`.\n"
		}
		if len(parts) == 2 {
			return renderDashboard(addr)
		}
		if len(parts) == 3 {
			switch parts[2] {
			case "inventory":
				return renderInventory(addr, 0)
			case "techniques":
				return renderTechniques(addr)
			case "cultivation":
				return renderCultivation(addr)
			}
		}
		// "player/<addr>/inventory/<offset>" — one page (10) of the
		// artifact section of the inventory (UP-10: the old page
		// rendered ALL owned artifacts).
		if len(parts) == 4 && parts[2] == "inventory" {
			off, err := strconv.ParseInt(parts[3], 10, 64)
			if err != nil || off < 0 {
				return unknownPath(path)
			}
			return renderInventory(addr, off)
		}
	}
	if len(parts) == 2 && parts[0] == "leaderboard" {
		off, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || off < 0 {
			return unknownPath(path)
		}
		return renderLeaderboardPage(off)
	}
	// "sects/<offset>" — one page (50) of the sect directory (UP-10).
	if len(parts) == 2 && parts[0] == "sects" {
		off, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || off < 0 {
			return unknownPath(path)
		}
		return renderSectsPage(off)
	}
	return unknownPath(path)
}

// unknownPath is the shared "no such route" page.
func unknownPath(path string) string {
	return "# The mists shift...\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (home), `player/<address>`, `world/locations`, `world/quests`, `artifacts`, `sects`, `sects/<offset>`, `leaderboard`, or `leaderboard/<offset>`.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# RealmCraft — The World\n\n")
	b.WriteString("A cultivation RPG on Gno.land. One character per soul; " +
		"harvest materials, cultivate qi, break through the stages, forge " +
		"living artifacts, learn techniques, found sects, and complete quests.\n\n")
	b.WriteString("## How to begin\n\n")
	b.WriteString("1. `CreateCharacter(name)` on `gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/players`.\n")
	b.WriteString("2. `Harvest(\"azure-river\")` here to gather Spirit Herbs.\n")
	b.WriteString("3. `Cultivate()` on `gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/cultivation`, then `Breakthrough()`.\n\n")
	// UP-19: fetch the location catalog once and reuse it for the count
	// and the iteration (the old code built the full list twice).
	locs := rules.Locations()
	b.WriteString("## Locations (" + strconv.Itoa(len(locs)) + ")\n\n")
	for _, l := range locs {
		b.WriteString("- **" + l.Name + "** (`" + l.ID + "`) — " + rules.MaterialName(l.MaterialID) +
			" x" + strconv.FormatInt(l.MaterialAmt, 10) + " — requires " + l.MinStage.Name() + "\n")
	}
	b.WriteString("\n## Routes\n\n")
	b.WriteString("- `/player/<address>` — dashboard; add `/inventory`, `/techniques`, or `/cultivation`.\n")
	b.WriteString("- `/world/locations` — harvest info; `/world/quests` — quests.\n")
	b.WriteString("- `/artifacts` — artifacts; `/sects` — sects; `/leaderboard` — top cultivators.\n")
	b.WriteString("\n- Characters registered: " + strconv.FormatInt(players.TotalPlayers(), 10) + "\n")
	b.WriteString("- Artifacts forged: " + strconv.FormatInt(artifacts.TotalArtifacts(), 10) + "\n")
	return b.String()
}

func renderDashboard(addr address) string {
	p := players.GetPlayer(addr)
	// UP-09: one ChainHeight read for every readiness line below.
	now := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# " + rules.SanitizeRender(p.Name) + "\n\n")
	b.WriteString("- Stage: **" + p.Stage.Name() + "**\n")
	b.WriteString("- XP: " + strconv.FormatInt(p.XP, 10) + "\n")
	b.WriteString("- HP: " + strconv.FormatInt(p.HP, 10) + "/" + strconv.FormatInt(p.MaxHP, 10) + "\n")
	b.WriteString("- Spirit: " + strconv.FormatInt(p.Spirit, 10) + "/" + strconv.FormatInt(p.MaxSpirit, 10) + "\n")
	b.WriteString("- Reputation: " + strconv.FormatInt(p.Reputation, 10) + "\n")
	if p.SectID != 0 {
		if s, ok := sects.GetSect(p.SectID); ok {
			b.WriteString("- Sect: **" + rules.SanitizeRender(s.Name) + "** (#" + strconv.FormatInt(p.SectID, 10) + ")\n")
		} else {
			b.WriteString("- Sect: #" + strconv.FormatInt(p.SectID, 10) + "\n")
		}
	} else {
		b.WriteString("- Sect: none\n")
	}
	b.WriteString("- Breakthroughs: " + strconv.FormatInt(p.Breakthroughs, 10) +
		" (failed: " + strconv.FormatInt(p.FailedBreakthroughs, 10) + ")\n")
	xpCost, spiritCost, matID, matAmt, chance := cultivation.Requirements(p.Stage)
	if p.Stage == types.StageAscendant {
		b.WriteString("- Next stage: none — Ascendant, the peak of the path.\n")
	} else {
		b.WriteString("- Next breakthrough: " + strconv.FormatInt(xpCost, 10) + " XP, " +
			strconv.FormatInt(spiritCost, 10) + " spirit")
		if matID != "" {
			b.WriteString(", " + rules.MaterialName(matID) + " x" + strconv.FormatInt(matAmt, 10))
		}
		b.WriteString(" — " + strconv.Itoa(chance) + "% chance\n")
	}
	// UP-09: cultivate readiness from the cultivation realm's read-only
	// getter (LastCultivateHeight), against the single height read above.
	if last, ok := cultivation.LastCultivateHeight(addr); ok {
		if now-last >= rules.CultivateCooldownBlocks {
			b.WriteString("- Cultivate: ready now\n")
		} else {
			readyAt := last + rules.CultivateCooldownBlocks
			b.WriteString("- Cultivate: ready in " + strconv.FormatInt(readyAt-now, 10) +
				" blocks (height " + strconv.FormatInt(readyAt, 10) + ")\n")
		}
	} else {
		b.WriteString("- Cultivate: ready now\n")
	}
	// UP-13: count-only getters — the dashboard used to load the whole
	// owned-artifact list, the whole learned map, and the whole completed
	// list just to print their lengths.
	equipped := artifacts.CountEquipped(addr)
	b.WriteString("- Artifacts: " + strconv.Itoa(artifacts.CountOwned(addr)) + " owned (" +
		strconv.Itoa(equipped) + " equipped)\n")
	b.WriteString("- Techniques learned: " + strconv.Itoa(techniques.LearnedCount(addr)) + "\n")
	b.WriteString("- Quests completed: " + strconv.Itoa(quests.CompletedCount(addr)) + " of " +
		strconv.Itoa(quests.TotalQuests()) + "\n")
	rec, fought := quests.GetGuardianRecord(addr)
	if !fought {
		b.WriteString("- Ashen Guardian: never fought — combat power " +
			strconv.FormatInt(quests.GuardianPower(addr), 10) + ", win chance " +
			strconv.Itoa(quests.WinChance(addr)) + "%\n")
	} else {
		b.WriteString("- Ashen Guardian: " + strconv.FormatInt(rec.Attempts, 10) +
			" attempts, " + strconv.FormatInt(rec.Victories, 10) + " victories, " +
			strconv.FormatInt(rec.Defeats, 10) + " defeats (last: " + rec.LastOutcome +
			") — combat power " + strconv.FormatInt(quests.GuardianPower(addr), 10) +
			", win chance " + strconv.Itoa(quests.WinChance(addr)) + "%")
		// UP-09: guardian readiness on the same height read as above.
		if rec.Victories > 0 {
			b.WriteString(" — the guardian is defeated")
		} else {
			remaining := rules.GuardianCooldownBlocks - (now - rec.LastAttemptHeight)
			if remaining <= 0 {
				b.WriteString(" — ready to fight again now")
			} else {
				b.WriteString(" — ready to fight again in " + strconv.FormatInt(remaining, 10) +
					" blocks (height " + strconv.FormatInt(rec.LastAttemptHeight+rules.GuardianCooldownBlocks, 10) + ")")
			}
		}
		b.WriteString("\n")
	}
	prefix := "/player/" + addr.String() + "/"
	b.WriteString("\nMore: `" + prefix + "inventory`, `" + prefix + "techniques`, `" + prefix + "cultivation`.\n")
	return b.String()
}

// renderInventory renders a player's materials plus one page (10) of
// their artifacts, in ID order (UP-10: the old page rendered ALL owned
// artifacts). An offset past the end is an empty artifact page with the
// total, not the empty-inventory text.
func renderInventory(addr address, offset int64) string {
	p := players.GetPlayer(addr)
	var b strings.Builder
	b.WriteString("# " + rules.SanitizeRender(p.Name) + " — Inventory\n\n")
	b.WriteString("## Materials\n\n")
	hasAny := false
	for _, id := range materialIDs {
		amt := players.GetMaterial(addr, id)
		if amt > 0 {
			b.WriteString("- " + rules.MaterialName(id) + " x" + strconv.FormatInt(amt, 10) + "\n")
			hasAny = true
		}
	}
	if !hasAny {
		b.WriteString("No materials. Harvest at `/world/locations`.\n")
	}
	b.WriteString("\n## Artifacts\n\n")
	arts, total := artifacts.ListByOwnerPaged(addr, offset, 10)
	b.WriteString("Showing " + strconv.Itoa(len(arts)) + " of " + strconv.FormatInt(total, 10) + " artifacts.\n\n")
	if len(arts) == 0 {
		if total == 0 {
			b.WriteString("No artifacts yet. Forge one with the crafting realm.\n")
		} else {
			b.WriteString("No artifacts on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " artifacts. First page: `/player/" +
				addr.String() + "/inventory`.\n")
		}
		return b.String()
	}
	for _, a := range arts {
		b.WriteString("- **" + a.Name + "** (#" + strconv.FormatInt(a.ID, 10) + ") — " +
			types.RarityName(a.Rarity) + " " + a.Category +
			" — Power " + strconv.FormatInt(a.Power, 10) +
			", Defense " + strconv.FormatInt(a.Defense, 10) +
			", Spirit +" + strconv.FormatInt(a.SpiritBonus, 10))
		if a.Equipped {
			b.WriteString(" [equipped]")
		}
		b.WriteString("\n  Provenance: " + a.CraftHistory + " — origin: " + a.MaterialOrigin + "\n")
	}
	if offset > 0 {
		prev := offset - 10
		if prev < 0 {
			prev = 0
		}
		b.WriteString("\nPrevious page: `/player/" + addr.String() + "/inventory/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(arts)) < total {
		b.WriteString("\nNext page: `/player/" + addr.String() + "/inventory/" + strconv.FormatInt(offset+10, 10) + "`.\n")
	}
	return b.String()
}

func renderTechniques(addr address) string {
	p := players.GetPlayer(addr)
	learned := techniques.LearnedList(addr)
	var b strings.Builder
	b.WriteString("# " + rules.SanitizeRender(p.Name) + " — Techniques\n\n")
	b.WriteString("## Learned\n\n")
	hasAny := false
	// UP-19: fetch the technique catalog once and reuse it for the
	// Learned and Library sections (the old code built it twice).
	allTechs := techniques.ListTechniques()
	for _, t := range allTechs {
		if lvl, ok := learned[t.ID]; ok && lvl > 0 {
			// UP-21: ID + energy cost + the level-up command (only
			// while below max level), same as the techniques realm page.
			b.WriteString("- **" + t.Name + "** (`" + t.ID + "`) — level " + strconv.Itoa(lvl) + "/" +
				strconv.Itoa(t.MaxLevel) + " — " + strconv.FormatInt(t.EnergyCost, 10) + " spirit per level")
			if lvl < t.MaxLevel {
				b.WriteString(" — level up with `LearnTechnique(\"" + t.ID + "\")`")
			} else {
				b.WriteString(" — max level")
			}
			b.WriteString("\n")
			hasAny = true
		}
	}
	if !hasAny {
		b.WriteString("No techniques learned yet. See the Library below.\n")
	}
	b.WriteString("\n## Library\n\n")
	for _, t := range allTechs {
		b.WriteString("- **" + t.Name + "** (`" + t.ID + "`) — requires " + t.MinStage.Name() +
			", " + strconv.FormatInt(t.EnergyCost, 10) + " spirit, max level " + strconv.Itoa(t.MaxLevel))
		if t.Prereq != "" {
			b.WriteString(", requires " + t.Prereq)
		}
		if t.OriginRealm == types.RealmSects {
			b.WriteString(", sect-bound (registered per sect)")
		}
		b.WriteString("\n  " + t.Desc + "\n")
	}
	return b.String()
}

func renderCultivation(addr address) string {
	p := players.GetPlayer(addr)
	var b strings.Builder
	b.WriteString("# " + rules.SanitizeRender(p.Name) + " — Cultivation\n\n")
	b.WriteString("- Stage: **" + p.Stage.Name() + "**\n")
	b.WriteString("- XP: " + strconv.FormatInt(p.XP, 10) + "\n")
	b.WriteString("- Spirit: " + strconv.FormatInt(p.Spirit, 10) + "/" + strconv.FormatInt(p.MaxSpirit, 10) + "\n")
	b.WriteString("- Breakthroughs: " + strconv.FormatInt(p.Breakthroughs, 10) +
		" (failed: " + strconv.FormatInt(p.FailedBreakthroughs, 10) + ")\n")
	b.WriteString("\n## Path of stages\n\n")
	for s := types.StageMortal; s <= types.StageAscendant; s++ {
		mark := "  "
		if s == p.Stage {
			mark = "> "
		}
		b.WriteString(mark + s.Name())
		if s < types.StageAscendant {
			xpCost, spiritCost, matID, matAmt, chance := cultivation.Requirements(s)
			b.WriteString(" — next: " + strconv.FormatInt(xpCost, 10) + " XP, " +
				strconv.FormatInt(spiritCost, 10) + " spirit")
			if matID != "" {
				b.WriteString(", " + rules.MaterialName(matID) + " x" + strconv.FormatInt(matAmt, 10))
			}
			b.WriteString(", " + strconv.Itoa(chance) + "% chance")
		}
		b.WriteString("\n")
	}
	b.WriteString("\nThe breakthrough roll is deterministic: it depends on the " +
		"block height, your address, and your attempt count. Success iff the " +
		"roll is below the chance — choose an auspicious hour. It is timing-" +
		"manipulable by design, not secure randomness.\n")
	return b.String()
}

func renderLocations() string {
	var b strings.Builder
	b.WriteString("# The World — Locations\n\n")
	b.WriteString("Harvest with `Harvest(\"<location-id>\")`. Each location grants one " +
		"material and then needs " + strconv.FormatInt(rules.HarvestCooldownBlocks, 10) +
		" blocks to recover before you can harvest it again.\n\n")
	for _, l := range rules.Locations() {
		b.WriteString("## " + l.Name + " (`" + l.ID + "`)\n\n")
		b.WriteString(l.Desc + "\n\n")
		b.WriteString("- Yields: " + rules.MaterialName(l.MaterialID) + " x" + strconv.FormatInt(l.MaterialAmt, 10) + "\n")
		b.WriteString("- Requires: " + l.MinStage.Name() + "\n")
		b.WriteString("- Danger: " + l.Danger + "\n\n")
	}
	return b.String()
}

func renderQuests() string {
	var b strings.Builder
	b.WriteString("# Quests\n\n")
	for _, q := range quests.ListQuests() {
		b.WriteString("## " + q.Name + " (`" + q.ID + "`)\n\n")
		b.WriteString(q.Desc + "\n\n")
		b.WriteString("- Requirement: " + q.Requirement + "\n")
		b.WriteString("- Rewards: " + strconv.FormatInt(q.RewardXP, 10) + " XP, " +
			strconv.FormatInt(q.RewardSpirit, 10) + " spirit")
		if q.RewardMaterial != "" {
			b.WriteString(", " + rules.MaterialName(q.RewardMaterial) + " x" + strconv.FormatInt(q.RewardMaterialAmt, 10))
		}
		b.WriteString(", reputation +" + strconv.FormatInt(q.RewardReputation, 10) + "\n\n")
	}
	b.WriteString("## The Ashen Guardian — combat\n\n")
	// UP-22: the guardian cost/cooldown/defeat text is derived from the
	// rule constants, not literals.
	b.WriteString("Challenge the guardian with `FightGuardian()` on `gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/quests`. " +
		"Each attempt costs " + strconv.FormatInt(rules.GuardianSpiritCost, 10) + " spirit + " +
		strconv.FormatInt(rules.GuardianHerbCost, 10) + " " + rules.MaterialName(rules.GuardianHerbID) + " and attempts are " +
		strconv.FormatInt(rules.GuardianCooldownBlocks, 10) + " blocks apart.\n\n")
	b.WriteString("Combat power = stage x20 + equipped artifact power + equipped defense / 2 + " +
		"total technique levels x10 + equipped spirit bonus / 5. The guardian's power is " +
		strconv.FormatInt(rules.GuardianPower, 10) + "; win chance is 30% at even power, " +
		"+/-1% per power above/below, clamped to 10-90%. The roll is deterministic (block " +
		"height, your address, attempt count) — choose an auspicious hour. Defeat costs " + strconv.FormatInt(rules.GuardianDefeatHP, 10) + " HP " +
		"(never below 1); victory completes the quest, grants its rewards, and restores HP to full.\n")
	return b.String()
}

func renderArtifacts() string {
	return "# Artifacts\n\n" +
		"Living artifacts carry their provenance on-chain: who forged them, " +
		"from what materials, and where those materials came from.\n\n" +
		"- Artifacts forged: " + strconv.FormatInt(artifacts.TotalArtifacts(), 10) + "\n" +
		"- See one in detail at `gno.land/r/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/artifacts` — `/artifacts/<id>`.\n" +
		"- See yours at `/player/<address>/inventory`.\n"
}

func renderSects() string {
	return renderSectsPage(0)
}

// renderSectsPage returns one page (50) of the sect directory. An offset
// past the end is an empty page with the total, not an error — and it
// says so, instead of the empty-collection text (UP-10: the old page
// showed only the first 50 with no offset route at all).
func renderSectsPage(offset int64) string {
	list, total := sects.ListSectsPaged(offset, 50)
	var b strings.Builder
	b.WriteString("# Sects\n\n")
	b.WriteString("Showing " + strconv.Itoa(len(list)) + " of " + strconv.FormatInt(total, 10) + " sects.\n\n")
	if len(list) == 0 {
		if total == 0 {
			b.WriteString("No sects yet. Found one with `CreateSect(name, motto)` — it costs 100 XP.\n")
		} else {
			b.WriteString("No sects on this page — offset " + strconv.FormatInt(offset, 10) +
				" is past the end of " + strconv.FormatInt(total, 10) + " sects. First page: `sects`.\n")
		}
		return b.String()
	}
	for _, s := range list {
		b.WriteString("## " + rules.SanitizeRender(s.Name) + " (#" + strconv.FormatInt(s.ID, 10) + ")\n\n")
		b.WriteString("\"" + rules.SanitizeRender(s.Motto) + "\"\n\n")
		b.WriteString("- Members: " + strconv.FormatInt(s.MemberCount, 10) +
			" — Reputation: " + strconv.FormatInt(s.Reputation, 10) +
			" — Achievements: " + strconv.FormatInt(s.AchievementCount, 10) + "\n")
		if len(s.Achievements) > 0 {
			for _, a := range s.Achievements {
				b.WriteString("  - " + a + "\n")
			}
		}
		b.WriteString("\n")
	}
	if offset > 0 {
		prev := offset - 50
		if prev < 0 {
			prev = 0
		}
		b.WriteString("Previous page: `sects/" + strconv.FormatInt(prev, 10) + "`.\n")
	}
	if offset+int64(len(list)) < total {
		b.WriteString("\nNext page: `sects/" + strconv.FormatInt(offset+50, 10) + "`.\n")
	}
	return b.String()
}

func renderLeaderboard() string {
	return renderLeaderboardPage(0)
}

// renderLeaderboardPage returns one page of the XP leaderboard:
// TopPlayers(offset, 10) plus the total, so callers can page through
// it. Ranks are absolute (offset + position). An offset past the end
// returns an empty page and the total, not an error.
func renderLeaderboardPage(offset int64) string {
	top, total := players.TopPlayers(offset, 10)
	var b strings.Builder
	b.WriteString("# Leaderboard — Top Cultivators\n\n")
	b.WriteString("Showing " + strconv.Itoa(len(top)) + " of " + strconv.FormatInt(total, 10) + " cultivators.\n\n")
	if len(top) == 0 {
		// UP-10: an offset past the end is NOT "no cultivators yet" —
		// the total right above it may be positive. Say which it is.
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
