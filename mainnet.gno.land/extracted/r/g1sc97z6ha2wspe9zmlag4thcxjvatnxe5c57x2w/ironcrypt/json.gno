package ironcrypt

import (
	"strconv"
	"strings"
)

func jsonStr(s string) string {
	out := "\""
	for _, r := range s {
		switch r {
		case '"':
			out += "\\\""
		case '\\':
			out += "\\\\"
		case '\b':
			out += "\\b"
		case '\f':
			out += "\\f"
		case '\n':
			out += "\\n"
		case '\r':
			out += "\\r"
		case '\t':
			out += "\\t"
		case '<':
			out += "\\u003c"
		case '>':
			out += "\\u003e"
		case '&':
			out += "\\u0026"
		case '\u2028':
			out += "\\u2028"
		case '\u2029':
			out += "\\u2029"
		default:
			if r < 0x20 || r == 0x7f {
				out += "\\u" + hex4(int(r))
			} else {
				out += string(r)
			}
		}
	}
	out += "\""
	return out
}

func hex4(v int) string {
	s := strconv.FormatInt(int64(v), 16)
	for len(s) < 4 {
		s = "0" + s
	}
	return s
}

func jsonBool(value bool) string {
	if value {
		return "true"
	}
	return "false"
}

func jsonInt(i int) string {
	return strconv.Itoa(i)
}

func jsonInt64(i int64) string {
	return strconv.FormatInt(i, 10)
}

func mdEscape(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "`", "\\`")
	s = strings.ReplaceAll(s, "*", "\\*")
	s = strings.ReplaceAll(s, "_", "\\_")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "#", "\\#")
	s = strings.ReplaceAll(s, "(", "\\(")
	s = strings.ReplaceAll(s, ")", "\\)")
	s = strings.ReplaceAll(s, "!", "\\!")
	s = strings.ReplaceAll(s, "~", "\\~")
	return s
}

func jsonStrList(items []string) string {
	out := "["
	for i := 0; i < len(items); i++ {
		if i > 0 {
			out += ","
		}
		out += jsonStr(items[i])
	}
	return out + "]"
}

func enemyJSON(enemy Enemy) string {
	return `{"name":` + jsonStr(enemy.Name) +
		`,"kind":` + jsonStr(enemy.Kind) +
		`,"floor":` + jsonInt(enemy.Floor) +
		`,"isBoss":` + jsonBool(enemy.IsBoss) +
		`,"hp":` + jsonInt(enemy.HP) +
		`,"maxHp":` + jsonInt(enemy.MaxHP) +
		`,"attack":` + jsonInt(enemyAttackPower(&enemy)) +
		`,"baseAttack":` + jsonInt(enemy.Attack) +
		`,"defense":` + jsonInt(enemy.Defense) +
		`,"rewardXp":` + jsonInt(enemy.RewardXP) +
		`,"intent":` + jsonStr(enemy.Intent) +
		`,"actions":` + jsonInt(enemy.Actions) +
		`,"enraged":` + jsonBool(enemy.Enraged) + `}`
}

func levelJSON(level LevelSpec) string {
	return `{"floor":` + jsonInt(level.Floor) +
		`,"title":` + jsonStr(level.Title) +
		`,"narration":` + jsonStr(level.Narration) +
		`,"enemyName":` + jsonStr(level.EnemyName) +
		`,"enemyKind":` + jsonStr(level.EnemyKind) +
		`,"enemyHp":` + jsonInt(level.EnemyHP) +
		`,"enemyAtk":` + jsonInt(level.EnemyAtk) +
		`,"enemyDef":` + jsonInt(level.EnemyDef) + `}`
}

func levelsJSON(h *Hero) string {
	out := "["
	for i := 0; i < MaxLevels; i++ {
		if i > 0 {
			out += ","
		}
		out += levelJSON(h.Levels[i])
	}
	return out + "]"
}

func heroJSON(h *Hero) string {
	st := statsFor(h)
	return `{"address":` + jsonStr(h.Address.String()) +
		`,"name":` + jsonStr(h.Name) +
		`,"class":` + jsonStr(string(h.Class)) +
		`,"level":` + jsonInt(h.Level) +
		`,"xp":` + jsonInt(h.XP) +
		`,"nextLevelXp":` + jsonInt(h.NextLevelXP) +
		`,"hp":` + jsonInt(minInt(h.HP, st.MaxHP)) +
		`,"maxHp":` + jsonInt(st.MaxHP) +
		`,"baseMaxHp":` + jsonInt(h.MaxHP) +
		`,"baseAttack":` + jsonInt(h.BaseAttack) +
		`,"baseDefense":` + jsonInt(h.BaseDefense) +
		`,"critChance":` + jsonInt(h.CritChance) +
		`,"effectiveAttack":` + jsonInt(st.Attack) +
		`,"effectiveDefense":` + jsonInt(st.Defense) +
		`,"effectiveCrit":` + jsonInt(st.Crit) +
		`,"skillName":` + jsonStr(classSkillName(h.Class)) +
		`,"skillCooldown":` + jsonInt(h.SkillCooldown) +
		`,"potions":` + jsonInt(h.Potions) +
		`,"currentFloor":` + jsonInt(h.CurrentFloor) +
		`,"adventureTitle":` + jsonStr(h.AdventureTitle) +
		`,"adventureSeed":` + jsonStr(h.AdventureSeed) +
		`,"campaignsWon":` + jsonInt(h.CampaignsWon) +
		`,"deaths":` + jsonInt(h.Deaths) +
		`,"kills":` + jsonInt(h.Kills) +
		`,"totalTurns":` + jsonInt(h.TotalTurns) +
		`,"bestFloor":` + jsonInt(h.BestFloor) +
		`,"score":` + jsonInt(h.Score()) +
		`,"turnNonce":` + jsonInt64(h.TurnNonce) + `}`
}

func heroAPI(h *Hero) string {
	return `{"found":true,"version":` + jsonStr(Version) +
		`,"campaignCleared":` + jsonBool(h.CurrentFloor == ClearedFloor) +
		`,"hero":` + heroJSON(h) +
		`,"levels":` + levelsJSON(h) +
		`,"currentFloor":` + jsonInt(h.CurrentFloor) +
		`,"enemy":` + enemyJSON(h.Enemy) +
		`,"lastEvents":` + jsonStrList(h.LastEvents) +
		`,"battleLog":` + jsonStrList(h.BattleLog) +
		`,"inventory":` + inventoryJSON(inventoryOrEmpty(h.Address)) + `}`
}

func leaderboardJSON() string {
	out := `{"leaderboard":[`
	count := 0
	leaderboard.IterateByOffset(0, MaxLeaderboardEntries, func(key string, value any) bool {
		entry := value.(*leaderboardEntry)
		if count > 0 {
			out += ","
		}
		out += `{"address":` + jsonStr(entry.Address) +
			`,"name":` + jsonStr(entry.Name) +
			`,"class":` + jsonStr(string(entry.Class)) +
			`,"campaignsWon":` + jsonInt(entry.CampaignsWon) +
			`,"currentFloor":` + jsonInt(entry.CurrentFloor) +
			`,"bestFloor":` + jsonInt(entry.BestFloor) +
			`,"level":` + jsonInt(entry.Level) +
			`,"kills":` + jsonInt(entry.Kills) +
			`,"score":` + jsonInt(entry.Score) + `}`
		count++
		return false
	})
	return out + `]}`
}

func statsJSON() string {
	return `{"version":` + jsonStr(Version) +
		`,"heroes":` + jsonInt(totalHeroes) +
		`,"adventures":` + jsonInt(totalAdventures) +
		`,"turns":` + jsonInt(totalTurns) +
		`,"kills":` + jsonInt(totalKills) +
		`,"campaigns":` + jsonInt(totalCampaigns) +
		`,"deaths":` + jsonInt(totalDeaths) + `}`
}

func catalogJSON() string {
	out := `{"items":[`
	count := 0
	for i := 0; i < len(catalogItemIDs); i++ {
		spec, ok := itemSpecByID(catalogItemIDs[i])
		if !ok {
			continue
		}
		if count > 0 {
			out += ","
		}
		out += `{"templateId":` + jsonStr(spec.ID) +
			`,"name":` + jsonStr(spec.Name) +
			`,"slot":` + jsonStr(spec.Slot) +
			`,"rarity":` + jsonStr(spec.Rarity) +
			`,"bonusStatA":` + jsonStr(spec.BonusStatA) +
			`,"bonusValueA":` + jsonInt(spec.BonusValueA) +
			`,"bonusStatB":` + jsonStr(spec.BonusStatB) +
			`,"bonusValueB":` + jsonInt(spec.BonusValueB) +
			`,"tokenId":` + jsonStr(spec.TokenID) +
			`,"description":` + jsonStr(spec.Description) + `}`
		count++
	}
	out += `],"relics":[`
	count = 0
	for i := 0; i < len(catalogRelicIDs); i++ {
		spec, ok := relicSpecByID(catalogRelicIDs[i])
		if !ok {
			continue
		}
		if count > 0 {
			out += ","
		}
		out += `{"id":` + jsonStr(spec.ID) +
			`,"name":` + jsonStr(spec.Name) +
			`,"bonusStat":` + jsonStr(spec.BonusStat) +
			`,"bonusValue":` + jsonInt(spec.BonusValue) + `}`
		count++
	}
	return out + `],"constants":{"startingGold":` + jsonInt(StartingGold) +
		`,"maxUpgradeLevel":` + jsonInt(MaxUpgradeLevel) +
		`,"upgradeBaseCost":` + jsonInt(UpgradeBaseCost) +
		`,"upgradePercent":` + jsonInt(UpgradePercent) +
		`,"defaultRelicId":` + jsonStr(DefaultRelicID) +
		`,"potionCost":` + jsonInt(PotionCost) +
		`,"maxPotions":` + jsonInt(MaxPotions) + `}}`
}
