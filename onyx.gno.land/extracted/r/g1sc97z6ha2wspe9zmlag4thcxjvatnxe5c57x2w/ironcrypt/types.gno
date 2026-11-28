package ironcrypt

import "strconv"

const (
	MaxLevels             = 5
	MinNameLen            = 3
	MaxNameLen            = 24
	MaxTitleLen           = 80
	MaxSeedLen            = 64
	MaxNarrationLen       = 300
	MaxEnemyNameLen       = 32
	MaxEnemyKindLen       = 24
	MaxEvents             = 10
	ClearedFloor          = 6
	MaxLeaderboardEntries = 10
	RankKeySpan           = 1000000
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

func (h *Hero) effectiveAttack() int {
	return h.BaseAttack
}

func (h *Hero) effectiveDefense() int {
	return h.BaseDefense
}

func (h *Hero) addEvent(event string) {
	h.LastEvents = append(h.LastEvents, event)
	if len(h.LastEvents) > MaxEvents {
		h.LastEvents = h.LastEvents[len(h.LastEvents)-MaxEvents:]
	}
}

func (h *Hero) gainXP(amount int) {
	h.XP += amount
	for h.XP >= h.NextLevelXP {
		h.XP -= h.NextLevelXP
		h.Level++
		h.NextLevelXP = 40 + h.Level*30
		h.MaxHP += 8
		h.HP = minInt(h.MaxHP, h.HP+20)
		h.BaseAttack += 2
		h.BaseDefense++
		h.addEvent("Level up: " + strconv.Itoa(h.Level))
	}
}

func (h *Hero) advanceFloor() {
	if h.CurrentFloor < MaxLevels {
		h.CurrentFloor++
	}
	h.HP = minInt(h.MaxHP, h.HP+h.MaxHP/6)
	h.SkillCooldown = 0
	h.addEvent("Floor " + strconv.Itoa(h.CurrentFloor))
}

func (h *Hero) resetForAdventure(title, seed string, levels [5]LevelSpec) {
	h.AdventureTitle = title
	h.AdventureSeed = seed
	h.Levels = levels
	h.CurrentFloor = 1
	h.Enemy = Enemy{}
	h.SkillCooldown = 0
	h.TurnNonce++
	h.LastEvents = []string{}
	h.addEvent("Adventure: " + title)
}
