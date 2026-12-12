package ironcrypt

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	heroes      = avl.NewTree()
	leaderboard = avl.NewTree()
	rankKeys    = avl.NewTree()

	// Global counters shown on the realm home page.
	totalHeroes     int
	totalAdventures int
	totalTurns      int
	totalKills      int
	totalCampaigns  int
	totalDeaths     int
)

type leaderboardEntry struct {
	Address      string
	Name         string
	Class        ClassType
	CampaignsWon int
	CurrentFloor int
	BestFloor    int
	Level        int
	Kills        int
	Score        int
}

func pad6(n int) string {
	s := strconv.Itoa(clamp(n, 0, 999999))
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func updateRanking(h *Hero) {
	addr := h.Address.String()
	if old := rankKeys.Get(addr); old != nil {
		leaderboard.Remove(old.(string))
	}
	score := h.Score()
	key := pad6(RankKeySpan-1-score) + ":" + addr
	leaderboard.Set(key, &leaderboardEntry{
		Address:      addr,
		Name:         h.Name,
		Class:        h.Class,
		CampaignsWon: h.CampaignsWon,
		CurrentFloor: h.CurrentFloor,
		BestFloor:    h.BestFloor,
		Level:        h.Level,
		Kills:        h.Kills,
		Score:        score,
	})
	rankKeys.Set(addr, key)
}

func getHero(addr address) *Hero {
	value := heroes.Get(addr.String())
	if value == nil {
		return nil
	}
	return value.(*Hero)
}

func mustHero(addr address) *Hero {
	h := getHero(addr)
	if h == nil {
		panic("hero not found")
	}
	return h
}

func saveHero(h *Hero) {
	heroes.Set(h.Address.String(), h)
	updateRanking(h)
}

// CreateHero creates (or re-forges) the caller's hero. Lifetime records such
// as wins, deaths, kills and best floor survive a re-forge.
func CreateHero(cur realm, name string, className string) {
	addr := cur.Previous().Address()
	rawName := strings.TrimSpace(name)
	if len(rawName) < MinNameLen || len(rawName) > MaxNameLen {
		panic("invalid hero name")
	}
	for _, r := range rawName {
		if r < 0x20 || r == 0x7f {
			panic("invalid hero name")
		}
	}
	class := ClassType(strings.ToLower(strings.TrimSpace(className)))
	stats, ok := classBase(class)
	if !ok {
		panic("invalid hero class")
	}

	h := &Hero{
		Address:     addr,
		Name:        cleanText(rawName, MaxNameLen),
		Class:       class,
		Level:       1,
		NextLevelXP: 40,
		HP:          stats.hp,
		MaxHP:       stats.hp,
		BaseAttack:  stats.attack,
		BaseDefense: stats.defense,
		CritChance:  stats.crit,
		Potions:     StartingPotions,
		LastEvents:  []string{},
		BattleLog:   []string{},
	}
	if previous := getHero(addr); previous != nil {
		h.CampaignsWon = previous.CampaignsWon
		h.Deaths = previous.Deaths
		h.Kills = previous.Kills
		h.TotalTurns = previous.TotalTurns
		h.BestFloor = previous.BestFloor
		h.TurnNonce = previous.TurnNonce
	} else {
		totalHeroes++
	}
	h.addEvent("Hero created")
	saveHero(h)
	chain.Emit("HeroCreated", "hero", addr.String(), "class", string(class))
}

func startAdventure(cur realm, adventureTitle string, adventureSeed string, levels [5]LevelSpec) {
	addr := cur.Previous().Address()
	h := mustHero(addr)
	if h.HP <= 0 {
		panic("hero is down")
	}
	if h.hasActiveAdventure() {
		panic("adventure in progress")
	}

	title := defaultText(adventureTitle, "Crypt Run", MaxTitleLen)
	seed := cleanText(adventureSeed, MaxSeedLen)
	if seed == "" {
		seed = "nonce-" + strconv.FormatInt(h.TurnNonce+1, 10)
	}

	raw := make([]LevelSpec, MaxLevels)
	for i := 0; i < MaxLevels; i++ {
		raw[i] = levels[i]
	}
	built := ValidateAndBuildLevels(raw)

	h.resetForAdventure(title, seed, built, statsFor(h).MaxHP)
	h.Enemy = buildEnemy(built[0])
	totalAdventures++
	saveHero(h)
	chain.Emit("AdventureStarted", "hero", addr.String(), "title", title)
}

// StartAdventureEncoded is the MsgCall entry point (gnoweb/Adena), since
// MsgCall only carries primitive arguments. levelsData holds 5 lines with 7
// tab-separated fields: title, narration, enemyName, enemyKind, hp, atk, def.
func StartAdventureEncoded(cur realm, adventureTitle string, adventureSeed string, levelsData string) {
	normalizedData := strings.ReplaceAll(levelsData, "\r\n", "\n")
	normalizedData = strings.TrimSuffix(normalizedData, "\n")
	lines := strings.Split(normalizedData, "\n")
	if len(lines) != MaxLevels {
		panic("invalid levels data")
	}
	var levels [5]LevelSpec
	for i := 0; i < MaxLevels; i++ {
		line := strings.TrimSuffix(lines[i], "\r")
		fields := strings.Split(line, "\t")
		if len(fields) != 7 {
			panic("invalid level line")
		}
		hp, err1 := strconv.Atoi(strings.TrimSpace(fields[4]))
		atk, err2 := strconv.Atoi(strings.TrimSpace(fields[5]))
		def, err3 := strconv.Atoi(strings.TrimSpace(fields[6]))
		if err1 != nil || err2 != nil || err3 != nil {
			panic("invalid level stats")
		}
		levels[i] = LevelSpec{
			Floor:     i + 1,
			Title:     fields[0],
			Narration: fields[1],
			EnemyName: fields[2],
			EnemyKind: fields[3],
			EnemyHP:   hp,
			EnemyAtk:  atk,
			EnemyDef:  def,
		}
	}
	startAdventure(cur, adventureTitle, adventureSeed, levels)
}

func activeHero(addr address) *Hero {
	h := mustHero(addr)
	if h.HP <= 0 {
		panic("hero is down")
	}
	if !h.hasActiveAdventure() {
		panic("no active adventure")
	}
	return h
}

// TakeTurn plays one manual combat turn: attack, skill, heal, potion or defend.
func TakeTurn(cur realm, action string) {
	h := activeHero(cur.Previous().Address())
	normalized := strings.ToLower(strings.TrimSpace(action))
	switch normalized {
	case ActionAttack, ActionDefend:
	case ActionSkill, ActionHeal:
		if h.SkillCooldown > 0 {
			panic("skill on cooldown")
		}
	case ActionPotion:
		if h.Potions <= 0 {
			panic("no potions left")
		}
	default:
		panic("invalid action")
	}

	h.Recording = true
	h.BattleLog = []string{}
	resolveTurn(h, normalized)
	h.Recording = false
	saveHero(h)
}

// FightFloor auto-resolves the current floor on-chain with a tactic
// (aggressive, balanced or careful). The full turn-by-turn log is stored in
// the hero's battle log so clients can replay the fight.
func FightFloor(cur realm, tactic string) {
	h := activeHero(cur.Previous().Address())
	normalized := strings.ToLower(strings.TrimSpace(tactic))
	if normalized == "" {
		normalized = TacticBalanced
	}
	if normalized != TacticAggressive && normalized != TacticBalanced && normalized != TacticCareful {
		panic("invalid tactic")
	}

	startFloor := h.CurrentFloor
	h.Recording = true
	h.BattleLog = []string{}
	h.addEvent("Auto-battle: " + normalized)
	for i := 0; i < MaxAutoTurns; i++ {
		if h.HP <= 0 || h.CurrentFloor != startFloor || h.Enemy.HP <= 0 {
			break
		}
		resolveTurn(h, chooseAction(h, statsFor(h), normalized))
	}
	if h.HP > 0 && h.CurrentFloor == startFloor {
		h.addEvent("The fight drags on")
	}
	h.Recording = false
	saveHero(h)
}

// BuyPotion spends gold from the on-chain inventory for one healing potion.
func BuyPotion(cur realm) {
	addr := cur.Previous().Address()
	h := mustHero(addr)
	if h.Potions >= MaxPotions {
		panic("potion bag is full")
	}
	inv := getInventory(addr)
	if inv == nil {
		panic("inventory not found")
	}
	if inv.Gold < PotionCost {
		panic("insufficient gold")
	}
	inv.Gold -= PotionCost
	inventories.Set(addr.String(), inv)
	h.Potions++
	h.addEvent("Bought a potion")
	saveHero(h)
}

// RetreatAdventure abandons the current adventure without dying.
func RetreatAdventure(cur realm) {
	h := activeHero(cur.Previous().Address())
	h.CurrentFloor = 0
	h.Enemy = Enemy{}
	h.SkillCooldown = 0
	h.Defending = false
	h.addEvent("Retreated to the surface")
	saveHero(h)
}

// ReviveHero brings a fallen hero back with full health.
func ReviveHero(cur realm) {
	h := mustHero(cur.Previous().Address())
	if h.HP > 0 {
		panic("hero is not down")
	}
	h.HP = statsFor(h).MaxHP
	h.CurrentFloor = 0
	h.Enemy = Enemy{}
	h.Levels = [5]LevelSpec{}
	h.AdventureTitle = ""
	h.AdventureSeed = ""
	h.SkillCooldown = 0
	h.Defending = false
	h.addEvent("Hero revived")
	saveHero(h)
}
