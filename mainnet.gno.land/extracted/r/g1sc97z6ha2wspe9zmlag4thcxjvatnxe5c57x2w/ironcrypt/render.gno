package ironcrypt

import (
	"strings"
)

const (
	realmWebPath = "/r/g1sc97z6ha2wspe9zmlag4thcxjvatnxe5c57x2w/ironcrypt"
	appURL       = "https://ironcrypt.vercel.app"
	barWidth     = 12
)

func normalizePath(path string) string {
	p := strings.TrimSpace(path)
	if i := strings.Index(p, "?"); i >= 0 {
		p = p[:i]
	}
	return strings.Trim(p, "/")
}

func heroLink(name, addr string) string {
	return "[" + mdEscape(name) + "](" + realmWebPath + ":hero/" + addr + ")"
}

func floorLabel(floor int) string {
	if floor <= 0 {
		return "—"
	}
	return "B" + jsonInt(minInt(floor, MaxLevels))
}

func hpBar(value, total int) string {
	if total <= 0 {
		return "`" + strings.Repeat("░", barWidth) + "`"
	}
	filled := clamp(value*barWidth/total, 0, barWidth)
	if value > 0 && filled == 0 {
		filled = 1
	}
	return "`" + strings.Repeat("█", filled) + strings.Repeat("░", barWidth-filled) + "` " +
		jsonInt(maxInt(0, value)) + "/" + jsonInt(total)
}

func intentLabel(e Enemy) string {
	if e.Intent == IntentHeavy {
		return "⚠️ Heavy strike — defend or stagger it"
	}
	return "Strike"
}

func renderHome() string {
	out := "# ⚔️ IronCrypt — Tactical On-Chain RPG\n\n" +
		"> Forge a hero, descend five floors of an AI-generated crypt and seal every turn on Gno.land.\n\n" +
		"**Play:** [" + strings.TrimPrefix(appURL, "https://") + "](" + appURL + ") · Realm v" + Version + "\n\n" +
		"## Crypt census\n\n" +
		"| Heroes | Adventures | Turns sealed | Monsters slain | Campaigns cleared | Fallen |\n" +
		"|---|---|---|---|---|---|\n" +
		"| " + jsonInt(totalHeroes) + " | " + jsonInt(totalAdventures) + " | " + jsonInt(totalTurns) +
		" | " + jsonInt(totalKills) + " | " + jsonInt(totalCampaigns) + " | " + jsonInt(totalDeaths) + " |\n\n" +
		"## Hall of Champions\n\n"

	if leaderboard.Size() == 0 {
		out += "_No heroes yet. Be the first to descend._\n\n"
	} else {
		out += "| # | Hero | Class | Wins | Best floor | Level | Kills | Score |\n" +
			"|---|---|---|---|---|---|---|---|\n"
		rank := 0
		leaderboard.IterateByOffset(0, MaxLeaderboardEntries, func(key string, value any) bool {
			entry := value.(*leaderboardEntry)
			rank++
			out += "| " + jsonInt(rank) + " | " + heroLink(entry.Name, entry.Address) +
				" | " + mdEscape(string(entry.Class)) + " | " + jsonInt(entry.CampaignsWon) +
				" | " + floorLabel(entry.BestFloor) + " | " + jsonInt(entry.Level) +
				" | " + jsonInt(entry.Kills) + " | " + jsonInt(entry.Score) + " |\n"
			return false
		})
		out += "\n"
	}

	out += "## How to play\n\n" +
		"Use the [web app](" + appURL + ") with Adena, or sign directly from gnoweb:\n\n" +
		"1. [Create a hero]($help&func=CreateHero&name=VALERIUS&className=warrior) — warrior, mage or rogue\n" +
		"2. [Initialize your inventory]($help&func=InitializeInventory&className=warrior) and [pick a relic]($help&func=SetStartingRelic&relicID=ash-amulet)\n" +
		"3. [Start an adventure]($help&func=StartAdventureEncoded) — 5 lines of `title, narration, enemy, kind, hp, atk, def` (tab separated); the web app generates them with AI\n" +
		"4. Fight turn by turn: [attack]($help&func=TakeTurn&action=attack) · [skill]($help&func=TakeTurn&action=skill) · " +
		"[heal]($help&func=TakeTurn&action=heal) · [potion]($help&func=TakeTurn&action=potion) · [defend]($help&func=TakeTurn&action=defend)\n" +
		"5. Or [auto-battle a whole floor]($help&func=FightFloor&tactic=balanced) with a tactic: aggressive, balanced or careful\n" +
		"6. Between fights: [buy a potion]($help&func=BuyPotion) · [upgrade your weapon]($help&func=UpgradeEquipped&slot=weapon) · " +
		"[equip loot]($help&func=EquipItem&templateID=ash-sword) · [unequip]($help&func=UnequipSlot&slot=shield) · [retreat]($help&func=RetreatAdventure) · [revive]($help&func=ReviveHero)\n\n" +
		"## Combat rules\n\n" +
		"- Enemies telegraph their next move. Every third enemy action is a **heavy strike** (x1.8 damage).\n" +
		"- **Defend** reduces a strike to 40% and a heavy strike to 25%.\n" +
		"- Floor 5 bosses **enrage** below half HP (+25% attack).\n" +
		"- Class skills share a cooldown with Heal: **Shield Bash** staggers and resets the heavy charge, " +
		"**Arcane Blast** ignores armor, **Shadow Strike** hits twice through armor.\n" +
		"- Gear matters: str/mag add attack, def adds defense, hp adds max HP, agi adds 3% crit. Upgrades add 25% per level.\n" +
		"- Loot: 25% item drop on floors 1-4, a potion on floors 2 and 4, and the legendary Golem Eye from the floor 5 boss.\n\n" +
		"## JSON API\n\n" +
		"`api/stats` · `api/leaderboard` · `api/catalog` · `api/hero/<address>`\n"
	return out
}

func renderLoadout(inv *Inventory) string {
	out := "## Loadout\n\n| Slot | Item | Upgrade |\n|---|---|---|\n"
	for i := 0; i < 4; i++ {
		item := "—"
		upgrade := "—"
		if id := inv.Loadout[i]; id != "" {
			item = mdEscape(ItemName(id))
			upgrade = "+" + jsonInt(inv.Upgrades[i])
		}
		out += "| " + slotName(i) + " | " + item + " | " + upgrade + " |\n"
	}
	return out + "\n"
}

func floorStatus(h *Hero, floor int) string {
	switch {
	case h.CurrentFloor == ClearedFloor || floor < h.CurrentFloor:
		return "✅ cleared"
	case floor == h.CurrentFloor:
		return "⚔️ fighting"
	}
	return "🔒 locked"
}

func renderAdventure(h *Hero) string {
	if h.AdventureTitle == "" {
		return "## Adventure\n\n_No adventure yet._\n\n"
	}
	out := "## Adventure: " + mdEscape(h.AdventureTitle) + "\n\n"
	switch {
	case h.CurrentFloor == ClearedFloor:
		out += "**Campaign cleared.**\n\n"
	case h.hasActiveAdventure():
		out += "Floor " + jsonInt(h.CurrentFloor) + " of 5\n\n"
	default:
		out += "_Adventure ended._\n\n"
	}
	out += "| Floor | Title | Enemy | Status |\n|---|---|---|---|\n"
	for i := 0; i < MaxLevels; i++ {
		level := h.Levels[i]
		out += "| " + floorLabel(level.Floor) + " | " + mdEscape(level.Title) + " | " +
			mdEscape(level.EnemyName) + " (" + mdEscape(level.EnemyKind) + ") | " + floorStatus(h, level.Floor) + " |\n"
	}
	out += "\n"
	if h.hasActiveAdventure() {
		level := h.Levels[h.CurrentFloor-1]
		e := h.Enemy
		out += "> " + mdEscape(level.Narration) + "\n\n" +
			"### Current enemy: " + mdEscape(e.Name) + "\n\n" +
			"HP " + hpBar(e.HP, e.MaxHP) + " · ATK " + jsonInt(enemyAttackPower(&e)) + " · DEF " + jsonInt(e.Defense) + "\n\n" +
			"Next move: " + intentLabel(e)
		if e.Enraged {
			out += " · 🔥 Enraged"
		}
		out += "\n\n"
	}
	return out
}

func renderLog(title string, lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	out := "## " + title + "\n\n"
	for i := 0; i < len(lines); i++ {
		out += "- " + mdEscape(lines[i]) + "\n"
	}
	return out + "\n"
}

func renderHeroPage(addrArg string) string {
	h := getHero(address(strings.TrimSpace(addrArg)))
	if h == nil {
		return "# Hero not found\n\n[Back to the crypt](" + realmWebPath + ")\n"
	}
	st := statsFor(h)
	inv := inventoryOrEmpty(h.Address)
	out := "# ⚔️ " + mdEscape(h.Name) + "\n\n" +
		"**" + mdEscape(string(h.Class)) + "** · Level " + jsonInt(h.Level) +
		" · Score " + jsonInt(h.Score()) + " · [Back to the crypt](" + realmWebPath + ")\n\n" +
		"HP " + hpBar(minInt(h.HP, st.MaxHP), st.MaxHP) + "\n\n" +
		"| Attack | Defense | Crit | Potions | Gold | Skill |\n|---|---|---|---|---|---|\n" +
		"| " + jsonInt(st.Attack) + " | " + jsonInt(st.Defense) + " | " + jsonInt(st.Crit) + "% | " +
		jsonInt(h.Potions) + "/" + jsonInt(MaxPotions) + " | " + jsonInt(inv.Gold) + " | " +
		classSkillName(h.Class)
	if h.SkillCooldown > 0 {
		out += " (cooldown " + jsonInt(h.SkillCooldown) + ")"
	}
	out += " |\n\n" +
		"## Record\n\n" +
		"Wins " + jsonInt(h.CampaignsWon) + " · Deaths " + jsonInt(h.Deaths) +
		" · Kills " + jsonInt(h.Kills) + " · Best floor " + floorLabel(h.BestFloor) +
		" · Turns " + jsonInt(h.TotalTurns) + " · Relic " + mdEscape(RelicName(inv.StartingRelic)) + "\n\n" +
		renderLoadout(inv) +
		renderAdventure(h) +
		renderLog("Last battle", h.BattleLog) +
		renderLog("Recent events", h.LastEvents)
	return out
}

func Render(path string) string {
	p := normalizePath(path)
	if strings.HasPrefix(p, "api/") {
		switch p {
		case "api/catalog":
			return catalogJSON()
		case "api/leaderboard":
			return leaderboardJSON()
		case "api/stats":
			return statsJSON()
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
	if p == "" {
		return renderHome()
	}
	if strings.HasPrefix(p, "hero/") {
		return renderHeroPage(strings.TrimPrefix(p, "hero/"))
	}
	return "# Not found\n\nUse `/` or `hero/<address>`.\n"
}
