// Render returns markdown pages for the quests realm.
// Routes: "" (quest list), "player/<address>" (completion status).
package quests

import (
	"strconv"
	"strings"

	"gno.land/p/g14ywrkae4z3uacryu0w5acwltv3u5uecdejp9g0/rules"
)

// Render returns markdown for the given path.
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# RealmCraft — Quests\n\n")
		b.WriteString("Four trials, each completable once. Call `CompleteQuest(questID)` when you meet the requirement.\n\n")
		for _, q := range ListQuests() {
			b.WriteString("## " + q.Name + " (`" + q.ID + "`)\n\n")
			b.WriteString(q.Desc + "\n\n")
			b.WriteString("- Requirement: " + q.Requirement + "\n")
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
		b.WriteString("Completed: " + strconv.Itoa(len(done)) + " of " + strconv.Itoa(len(ListQuests())) + "\n\n")
		for _, q := range ListQuests() {
			mark := "[ ]"
			if doneSet[q.ID] {
				mark = "[x]"
			}
			b.WriteString("- " + mark + " **" + q.Name + "** — " + q.Requirement + "\n")
		}
		b.WriteString("\n## The Ashen Guardian\n\n")
		rec, fought := GetGuardianRecord(addr)
		if !fought {
			b.WriteString("Never fought. Combat power " + strconv.FormatInt(GuardianPower(addr), 10) +
				" — win chance " + strconv.Itoa(WinChance(addr)) + "% against guardian power " +
				strconv.FormatInt(rules.GuardianPower, 10) + ".\n")
		} else {
			b.WriteString("Attempts: " + strconv.FormatInt(rec.Attempts, 10) +
				" — Victories: " + strconv.FormatInt(rec.Victories, 10) +
				" — Defeats: " + strconv.FormatInt(rec.Defeats, 10) + "\n")
			b.WriteString("Last outcome: " + rec.LastOutcome +
				" (height " + strconv.FormatInt(rec.LastAttemptHeight, 10) + ")\n")
			b.WriteString("Best power: " + strconv.FormatInt(rec.BestPower, 10) +
				" — current power " + strconv.FormatInt(GuardianPower(addr), 10) +
				" — win chance " + strconv.Itoa(WinChance(addr)) + "%\n")
		}
		b.WriteString("Each attempt costs 30 spirit + 1 Spirit Herb; attempts are " +
			strconv.FormatInt(rules.GuardianCooldownBlocks, 10) +
			" blocks apart. Defeat costs 20 HP (never below 1); victory restores HP to full.\n")
		return b.String()
	}
	return "# Unknown path\n\nUnknown path `" + rules.SanitizeRender(path) + "`. Try `` (quest list) or `player/<address>`.\n"
}
