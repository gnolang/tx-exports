// Render returns markdown pages for the quests realm.
// Routes: "" (quest list), "player/<address>" (completion status).
package quests

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
)

// Render returns markdown for the given path.
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Quests\n\n")
		b.WriteString("Four trials, each completable once. Complete a quest with `CompleteQuest(questID)` " +
			"when you meet its requirement — except the Ashen Guardian, which you complete by " +
			"winning a `FightGuardian()` combat (victory auto-completes it).\n\n")
		for _, q := range ListQuests() {
			b.WriteString("## " + q.Name + " (`" + q.ID + "`)\n\n")
			b.WriteString(q.Desc + "\n\n")
			b.WriteString("- Requirement: " + q.Requirement + "\n")
			if q.ID == "ashen-guardian" {
				b.WriteString("- Complete with: `FightGuardian()` — victory completes this quest; " +
					"`CompleteQuest` cannot claim it.\n")
			} else {
				b.WriteString("- Complete with: `CompleteQuest(\"" + q.ID + "\")`\n")
			}
			b.WriteString("- Rewards: +" + strconv.FormatInt(q.RewardXP, 10) + " XP")
			if q.RewardSpirit > 0 {
				b.WriteString(", +" + strconv.FormatInt(q.RewardSpirit, 10) + " spirit")
			}
			if q.RewardMaterial != "" && q.RewardMaterialAmt > 0 {
				b.WriteString(", +" + strconv.FormatInt(q.RewardMaterialAmt, 10) + "x " + rules.MaterialName(q.RewardMaterial))
			}
			if q.RewardReputation != 0 {
				b.WriteString(", +" + strconv.FormatInt(q.RewardReputation, 10) + " reputation")
			}
			b.WriteString("\n\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "player" {
		addr := address(parts[1])
		done := CompletedList(addr)
		doneSet := make(map[string]bool)
		for _, id := range done {
			doneSet[id] = true
		}
		var b strings.Builder
		b.WriteString("# Quest Status — `" + rules.SanitizeRender(parts[1]) + "`\n\n")
		// UP-19: fetch the quest list once and reuse it for the count
		// and the iteration (the old code built the full list twice).
		allQuests := ListQuests()
		b.WriteString("Completed: " + strconv.Itoa(len(done)) + " of " + strconv.Itoa(len(allQuests)) + "\n\n")
		for _, q := range allQuests {
			mark := "[ ]"
			if doneSet[q.ID] {
				mark = "[x]"
			}
			b.WriteString("- " + mark + " **" + q.Name + "** — " + q.Requirement + "\n")
		}
		b.WriteString("\n## The Ashen Guardian\n\n")
		// UP-08: power is computed ONCE here and the chance derived from
		// it; the old code called GuardianPower + WinChance (which itself
		// calls GuardianPower) in each branch below, computing power twice.
		power := GuardianPower(addr)
		chance := rules.GuardianChance(power)
		rec, fought := GetGuardianRecord(addr)
		if !fought {
			b.WriteString("Never fought. Combat power " + strconv.FormatInt(power, 10) +
				" — win chance " + strconv.Itoa(chance) + "% against guardian power " +
				strconv.FormatInt(rules.GuardianPower, 10) + ".\n")
		} else {
			b.WriteString("Attempts: " + strconv.FormatInt(rec.Attempts, 10) +
				" — Victories: " + strconv.FormatInt(rec.Victories, 10) +
				" — Defeats: " + strconv.FormatInt(rec.Defeats, 10) + "\n")
			b.WriteString("Last outcome: " + rec.LastOutcome +
				" (height " + strconv.FormatInt(rec.LastAttemptHeight, 10) + ")\n")
			b.WriteString("Best power: " + strconv.FormatInt(rec.BestPower, 10) +
				" — current power " + strconv.FormatInt(power, 10) +
				" — win chance " + strconv.Itoa(chance) + "%\n")
		}
		// UP-09: guardian readiness, not just history. A victory ends
		// the fight for good; otherwise the next attempt is allowed
		// once the 15-block cooldown has passed since the last attempt.
		if fought {
			if rec.Victories > 0 {
				b.WriteString("The guardian is defeated — the quest is complete; no more fights.\n")
			} else {
				now := runtime.ChainHeight()
				remaining := rules.GuardianCooldownBlocks - (now - rec.LastAttemptHeight)
				if remaining <= 0 {
					b.WriteString("Ready to fight again now.\n")
				} else {
					b.WriteString("Ready to fight again in " + strconv.FormatInt(remaining, 10) +
						" blocks (height " + strconv.FormatInt(rec.LastAttemptHeight+rules.GuardianCooldownBlocks, 10) + ").\n")
				}
			}
		}
		// UP-22: the cost/cooldown/defeat text is derived from the rule
		// constants, not literals — a tuning change can no longer leave
		// the page describing stale numbers.
		b.WriteString("Each attempt costs " + strconv.FormatInt(rules.GuardianSpiritCost, 10) + " spirit + " +
			strconv.FormatInt(rules.GuardianHerbCost, 10) + " " + rules.MaterialName(rules.GuardianHerbID) + "; attempts are " +
			strconv.FormatInt(rules.GuardianCooldownBlocks, 10) +
			" blocks apart. Defeat costs " + strconv.FormatInt(rules.GuardianDefeatHP, 10) + " HP (never below 1); victory restores HP to full.\n")
		return b.String()
	}
	return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (quest list) or `player/<address>`.\n"
}
