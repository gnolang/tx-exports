package ironcrypt

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	heroes      = avl.NewTree()
	leaderboard = avl.NewTree()
	rankKeys    = avl.NewTree()
)

type leaderboardEntry struct {
	Address      string
	Name         string
	Class        ClassType
	CampaignsWon int
	CurrentFloor int
	Level        int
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
	key := pad6(RankKeySpan-1-h.CampaignsWon) + ":" + pad6(RankKeySpan-1-h.CurrentFloor) + ":" + pad6(RankKeySpan-1-h.Level) + ":" + addr
	leaderboard.Set(key, &leaderboardEntry{
		Address:      addr,
		Name:         h.Name,
		Class:        h.Class,
		CampaignsWon: h.CampaignsWon,
		CurrentFloor: h.CurrentFloor,
		Level:        h.Level,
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

	wins, deaths := 0, 0
	if previous := getHero(addr); previous != nil {
		wins, deaths = previous.CampaignsWon, previous.Deaths
	}

	h := &Hero{
		Address:       addr,
		Name:          cleanText(rawName, MaxNameLen),
		Class:         class,
		Level:         1,
		XP:            0,
		NextLevelXP:   40,
		HP:            stats.hp,
		MaxHP:         stats.hp,
		BaseAttack:    stats.attack,
		BaseDefense:   stats.defense,
		CritChance:    stats.crit,
		SkillCooldown: 0,
		CurrentFloor:  0,
		Levels:        [5]LevelSpec{},
		Enemy:         Enemy{},
		CampaignsWon:  wins,
		Deaths:        deaths,
		TurnNonce:     0,
		LastEvents:    []string{},
	}
	h.addEvent("Hero created")
	heroes.Set(addr.String(), h)
	updateRanking(h)
}

func startAdventure(cur realm, adventureTitle string, adventureSeed string, levels [5]LevelSpec) {
	addr := cur.Previous().Address()
	h := getHero(addr)
	if h == nil {
		panic("hero not found")
	}
	if h.HP <= 0 {
		panic("hero is down")
	}
	if h.CurrentFloor >= 1 && h.CurrentFloor <= MaxLevels {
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

	h.resetForAdventure(title, seed, built)
	h.Enemy = buildEnemy(built[0])
	heroes.Set(addr.String(), h)
	updateRanking(h)
}

// StartAdventureEncoded es el punto de entrada invocable desde MsgCall
// (gnoweb/Adena), ya que MsgCall solo transporta argumentos primitivos.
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
		hp, err1 := strconv.Atoi(fields[4])
		atk, err2 := strconv.Atoi(fields[5])
		def, err3 := strconv.Atoi(fields[6])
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

func TakeTurn(cur realm, action string) {
	addr := cur.Previous().Address()
	h := getHero(addr)
	if h == nil {
		panic("hero not found")
	}
	if h.HP <= 0 {
		panic("hero is down")
	}
	if h.CurrentFloor < 1 || h.CurrentFloor > MaxLevels {
		panic("no active adventure")
	}
	normalized := strings.ToLower(strings.TrimSpace(action))
	if normalized != "attack" && normalized != "skill" && normalized != "heal" {
		panic("invalid action")
	}

	resolveTurn(h, normalized)
	heroes.Set(addr.String(), h)
	updateRanking(h)
}

func ReviveHero(cur realm) {
	addr := cur.Previous().Address()
	h := getHero(addr)
	if h == nil {
		panic("hero not found")
	}
	if h.HP > 0 {
		panic("hero is not down")
	}
	h.HP = h.MaxHP
	h.CurrentFloor = 0
	h.Enemy = Enemy{}
	h.Levels = [5]LevelSpec{}
	h.AdventureTitle = ""
	h.AdventureSeed = ""
	h.SkillCooldown = 0
	h.addEvent("Hero revived")
	heroes.Set(addr.String(), h)
	updateRanking(h)
}
