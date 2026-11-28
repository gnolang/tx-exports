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

func enemyJSON(enemy Enemy) string {
	return `{"name":` + jsonStr(enemy.Name) +
		`,"kind":` + jsonStr(enemy.Kind) +
		`,"floor":` + jsonInt(enemy.Floor) +
		`,"isBoss":` + jsonBool(enemy.IsBoss) +
		`,"hp":` + jsonInt(enemy.HP) +
		`,"maxHp":` + jsonInt(enemy.MaxHP) +
		`,"attack":` + jsonInt(enemy.Attack) +
		`,"defense":` + jsonInt(enemy.Defense) +
		`,"rewardXp":` + jsonInt(enemy.RewardXP) + `}`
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

func eventsJSON(h *Hero) string {
	out := "["
	for i := 0; i < len(h.LastEvents); i++ {
		if i > 0 {
			out += ","
		}
		out += jsonStr(h.LastEvents[i])
	}
	return out + "]"
}

func heroJSON(h *Hero) string {
	return `{"address":` + jsonStr(h.Address.String()) +
		`,"name":` + jsonStr(h.Name) +
		`,"class":` + jsonStr(string(h.Class)) +
		`,"level":` + jsonInt(h.Level) +
		`,"xp":` + jsonInt(h.XP) +
		`,"nextLevelXp":` + jsonInt(h.NextLevelXP) +
		`,"hp":` + jsonInt(h.HP) +
		`,"maxHp":` + jsonInt(h.MaxHP) +
		`,"baseAttack":` + jsonInt(h.BaseAttack) +
		`,"baseDefense":` + jsonInt(h.BaseDefense) +
		`,"critChance":` + jsonInt(h.CritChance) +
		`,"skillCooldown":` + jsonInt(h.SkillCooldown) +
		`,"currentFloor":` + jsonInt(h.CurrentFloor) +
		`,"adventureTitle":` + jsonStr(h.AdventureTitle) +
		`,"adventureSeed":` + jsonStr(h.AdventureSeed) +
		`,"campaignsWon":` + jsonInt(h.CampaignsWon) +
		`,"deaths":` + jsonInt(h.Deaths) +
		`,"turnNonce":` + jsonInt64(h.TurnNonce) + `}`
}

func heroAPI(h *Hero) string {
	campaignCleared := "false"
	if h.CurrentFloor == ClearedFloor {
		campaignCleared = "true"
	}
	return `{"found":true,"campaignCleared":` + campaignCleared +
		`,"hero":` + heroJSON(h) +
		`,"levels":` + levelsJSON(h) +
		`,"currentFloor":` + jsonInt(h.CurrentFloor) +
		`,"enemy":` + enemyJSON(h.Enemy) +
		`,"lastEvents":` + eventsJSON(h) +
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
			`,"level":` + jsonInt(entry.Level) + `}`
		count++
		return false
	})
	return out + `]}`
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
		`,"defaultRelicId":` + jsonStr(DefaultRelicID) + `}}`
}

func normalizePath(path string) string {
	p := strings.TrimSpace(path)
	p = strings.Trim(p, "/")
	if i := strings.Index(p, "?"); i >= 0 {
		p = p[:i]
	}
	return p
}

func renderHome() string {
	out := "# IronCrypt\n\n" +
		"Turn-based pixel RPG realm. Five-floor campaigns generated by Groq and sealed on-chain.\n\n" +
		"## Commands\n\n" +
		"- [CreateHero]($help&func=CreateHero) — create or reset your hero\n" +
		"- [InitializeInventory]($help&func=InitializeInventory) — create your on-chain inventory\n" +
		"- [SetStartingRelic]($help&func=SetStartingRelic&relicID=ash-amulet) — choose your starting relic\n" +
		"- [EquipItem]($help&func=EquipItem&templateID=ash-sword) — equip a backpack item\n" +
		"- [UnequipSlot]($help&func=UnequipSlot&slot=shield) — move an item to the backpack\n" +
		"- [UpgradeEquipped]($help&func=UpgradeEquipped&slot=weapon) — spend gold to upgrade\n" +
		"- [StartAdventureEncoded]($help&func=StartAdventureEncoded) — load a five-floor campaign\n" +
		"- [TakeTurn]($help&func=TakeTurn) — attack, skill or heal\n" +
		"- [ReviveHero]($help&func=ReviveHero) — return after a defeat\n\n" +
		"## TxLinks\n\n" +
		"- [create hero]($help&func=CreateHero&name=VALERIUS&className=warrior)\n" +
		"- [initialize inventory]($help&func=InitializeInventory&className=warrior)\n" +
		"- [set starting relic]($help&func=SetStartingRelic&relicID=ash-amulet)\n" +
		"- [equip item]($help&func=EquipItem&templateID=ash-sword)\n" +
		"- [unequip slot]($help&func=UnequipSlot&slot=shield)\n" +
		"- [upgrade equipped]($help&func=UpgradeEquipped&slot=weapon)\n" +
		"- [attack]($help&func=TakeTurn&action=attack)\n\n" +
		"## Leaderboard\n\n"
	leaderboard.IterateByOffset(0, 5, func(key string, value any) bool {
		entry := value.(*leaderboardEntry)
		out += "- " + mdEscape(entry.Name) + " — wins " + jsonInt(entry.CampaignsWon) +
			", floor " + jsonInt(entry.CurrentFloor) + ", level " + jsonInt(entry.Level) + "\n"
		return false
	})
	return out
}

func renderHeroPage(addrArg string) string {
	h := getHero(address(strings.TrimSpace(addrArg)))
	if h == nil {
		return "# Hero not found\n"
	}
	inv := inventoryOrEmpty(h.Address)
	loadout := "## Loadout\n\n"
	for i := 0; i < 4; i++ {
		item := "empty"
		if inv.Loadout[i] != "" {
			item = mdEscape(inv.Loadout[i]) + " (+" + jsonInt(inv.Upgrades[i]) + ")"
		}
		loadout += "- " + mdEscape(slotName(i)) + ": " + item + "\n"
	}
	out := "# " + mdEscape(h.Name) + "\n\n" +
		"Class: " + mdEscape(string(h.Class)) + " · Level " + jsonInt(h.Level) +
		" · HP " + jsonInt(h.HP) + "/" + jsonInt(h.MaxHP) +
		" · Wins " + jsonInt(h.CampaignsWon) + "\n\n" +
		"Gold: " + jsonInt(inv.Gold) + " · Starting relic: " + mdEscape(inv.StartingRelic) + "\n\n" +
		loadout + "\n" +
		"## " + mdEscape(h.AdventureTitle) + "\n\n"
	if h.CurrentFloor == ClearedFloor {
		out += "Campaign cleared\n\n"
	} else {
		out += "Floor " + jsonInt(h.CurrentFloor) + " of 5\n\n"
	}
	for i := 0; i < MaxLevels; i++ {
		level := h.Levels[i]
		out += "### " + jsonInt(level.Floor) + ". " + mdEscape(level.Title) + "\n\n" +
			mdEscape(level.Narration) + "\n\n" +
			"Enemy: " + mdEscape(level.EnemyName) + " (" + mdEscape(level.EnemyKind) + ")\n\n"
	}
	out += "## Current enemy\n\n" +
		mdEscape(h.Enemy.Name) + " · HP " + jsonInt(h.Enemy.HP) + "/" + jsonInt(h.Enemy.MaxHP) +
		" · ATK " + jsonInt(h.Enemy.Attack) + " · DEF " + jsonInt(h.Enemy.Defense) + "\n\n" +
		"## Recent events\n\n"
	for i := 0; i < len(h.LastEvents); i++ {
		out += "- " + mdEscape(h.LastEvents[i]) + "\n"
	}
	return out
}

func Render(path string) string {
	p := normalizePath(path)
	if strings.HasPrefix(p, "api/") {
		if p == "api/catalog" {
			return catalogJSON()
		}
		if p == "api/leaderboard" {
			return leaderboardJSON()
		}
		if strings.HasPrefix(p, "api/hero/") {
			h := getHero(address(strings.TrimSpace(strings.TrimPrefix(p, "api/hero/"))))
			if h == nil {
				return `{"found":false}`
			}
			return heroAPI(h)
		}
		return `{"found":false}`
	}
	if p == "" || p == "/" {
		return renderHome()
	}
	if strings.HasPrefix(p, "hero/") {
		return renderHeroPage(strings.TrimPrefix(p, "hero/"))
	}
	return "# Not found\n\nUse `/` or `hero/<address>`.\n"
}
