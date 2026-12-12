package ironcrypt

import "strconv"

const (
	Version               = "2.0.0"
	MaxLevels             = 5
	MinNameLen            = 3
	MaxNameLen            = 24
	MaxTitleLen           = 80
	MaxSeedLen            = 64
	MaxNarrationLen       = 300
	MaxEnemyNameLen       = 32
	MaxEnemyKindLen       = 24
	MaxEvents             = 10
	MaxBattleLog          = 80
	MaxAutoTurns          = 40
	ClearedFloor          = 6
	MaxLeaderboardEntries = 10
	RankKeySpan           = 1000000
	StartingPotions       = 2
	MaxPotions            = 5
	PotionCost            = 40
	PotionHealPercent     = 40
	HeavyEvery            = 3
	CampaignBonusGold     = 100
	LootChancePercent     = 25
)

// Player actions accepted by TakeTurn.
const (
	ActionAttack = "attack"
	ActionSkill  = "skill"
	ActionHeal   = "heal"
	ActionPotion = "potion"
	ActionDefend = "defend"
)

// Enemy intents, telegraphed one turn ahead so the player can react.
const (
	IntentStrike = "strike"
	IntentHeavy  = "heavy"
)

// Auto-battle tactics accepted by FightFloor.
const (
	TacticAggressive = "aggressive"
	TacticBalanced   = "balanced"
	TacticCareful    = "careful"
)

type ClassType string

const (
	ClassWarrior ClassType = "warrior"
	ClassMage    ClassType = "mage"
	ClassRogue   ClassType = "rogue"
)

type LevelSpec struct {
	Floor     int
	Title     string
	Narration string
	EnemyName string
	EnemyKind string
	EnemyHP   int
	EnemyAtk  int
	EnemyDef  int
}

type Enemy struct {
	Name     string
	Kind     string
	Floor    int
	IsBoss   bool
	HP       int
	MaxHP    int
	Attack   int
	Defense  int
	RewardXP int
	Intent   string
	Actions  int
	Enraged  bool
}

type Hero struct {
	Address        address
	Name           string
	Class          ClassType
	Level          int
	XP             int
	NextLevelXP    int
	HP             int
	MaxHP          int
	BaseAttack     int
	BaseDefense    int
	CritChance     int
	SkillCooldown  int
	CurrentFloor   int
	AdventureTitle string
	AdventureSeed  string
	Levels         [5]LevelSpec
	Enemy          Enemy
	CampaignsWon   int
	Deaths         int
	TurnNonce      int64
	LastEvents     []string
	Potions        int
	Kills          int
	TotalTurns     int
	BestFloor      int
	Defending      bool
	BattleLog      []string
	Recording      bool
}

type classStats struct {
	hp      int
	attack  int
	defense int
	crit    int
}

func classBase(class ClassType) (classStats, bool) {
	switch class {
	case ClassWarrior:
		return classStats{hp: 140, attack: 16, defense: 7, crit: 12}, true
	case ClassMage:
		return classStats{hp: 115, attack: 18, defense: 4, crit: 15}, true
	case ClassRogue:
		return classStats{hp: 125, attack: 15, defense: 5, crit: 25}, true
	}
	return classStats{}, false
}

func classSkillName(class ClassType) string {
	switch class {
	case ClassWarrior:
		return "Shield Bash"
	case ClassMage:
		return "Arcane Blast"
	}
	return "Shadow Strike"
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

// Score orders the leaderboard: campaigns first, then depth, level and kills.
func (h *Hero) Score() int {
	return h.CampaignsWon*1000 + h.BestFloor*100 + h.Level*10 + minInt(h.Kills, 9)
}

func (h *Hero) hasActiveAdventure() bool {
	return h.CurrentFloor >= 1 && h.CurrentFloor <= MaxLevels
}

func (h *Hero) addEvent(event string) {
	h.LastEvents = append(h.LastEvents, event)
	if len(h.LastEvents) > MaxEvents {
		h.LastEvents = h.LastEvents[len(h.LastEvents)-MaxEvents:]
	}
	if h.Recording {
		h.BattleLog = append(h.BattleLog, event)
		if len(h.BattleLog) > MaxBattleLog {
			h.BattleLog = h.BattleLog[len(h.BattleLog)-MaxBattleLog:]
		}
	}
}

func (h *Hero) gainXP(amount int) {
	h.XP += amount
	for h.XP >= h.NextLevelXP {
		h.XP -= h.NextLevelXP
		h.Level++
		h.NextLevelXP = 40 + h.Level*30
		h.MaxHP += 8
		h.HP += 20
		h.BaseAttack += 2
		h.BaseDefense++
		h.addEvent("Level up: " + strconv.Itoa(h.Level))
	}
}

func (h *Hero) advanceFloor(maxHP int) {
	if h.CurrentFloor < MaxLevels {
		h.CurrentFloor++
	}
	h.HP = minInt(maxHP, h.HP+maxHP/6)
	h.SkillCooldown = 0
	h.Defending = false
	h.addEvent("Floor " + strconv.Itoa(h.CurrentFloor))
}

func (h *Hero) resetForAdventure(title, seed string, levels [5]LevelSpec, maxHP int) {
	h.AdventureTitle = title
	h.AdventureSeed = seed
	h.Levels = levels
	h.CurrentFloor = 1
	h.HP = maxHP
	h.Enemy = Enemy{}
	h.SkillCooldown = 0
	h.Defending = false
	h.TurnNonce++
	h.LastEvents = []string{}
	h.BattleLog = []string{}
	h.addEvent("Adventure: " + title)
}
