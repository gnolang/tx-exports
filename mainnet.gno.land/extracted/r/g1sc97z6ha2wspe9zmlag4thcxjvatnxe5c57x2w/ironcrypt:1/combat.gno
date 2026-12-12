package ironcrypt

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"chain/runtime"
)

// lootTable lists the items that can drop on floors 1-4 (the legendary
// Golem Eye is reserved for the floor 5 boss).
var lootTable = [7]string{
	"ash-sword",
	"runic-buckler",
	"crypt-chainmail",
	"runic-staff",
	"aether-robe",
	"twin-daggers",
	"shadow-jerkin",
}

func clamp(value, low, high int) int {
	if value < low {
		return low
	}
	if value > high {
		return high
	}
	return value
}

func cleanText(raw string, max int) string {
	s := strings.TrimSpace(raw)
	out := ""
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			continue
		}
		size := len(string(r))
		if len(out)+size > max {
			break
		}
		out += string(r)
	}
	return strings.TrimSpace(out)
}

func defaultText(raw, fallback string, max int) string {
	s := cleanText(raw, max)
	if s == "" {
		return fallback
	}
	return s
}

func floorBounds(floor int) (minHP, maxHP, minAtk, maxAtk, minDef, maxDef int) {
	switch floor {
	case 1:
		return 24, 34, 7, 10, 1, 2
	case 2:
		return 36, 50, 10, 14, 2, 4
	case 3:
		return 50, 68, 14, 18, 3, 5
	case 4:
		return 66, 88, 18, 23, 5, 7
	default:
		return 95, 130, 23, 28, 7, 9
	}
}

func ValidateAndBuildLevels(rawLevels []LevelSpec) [5]LevelSpec {
	var levels [5]LevelSpec
	seen := [5]bool{}
	if len(rawLevels) != MaxLevels {
		panic("adventure must contain exactly 5 levels")
	}
	for _, raw := range rawLevels {
		if raw.Floor < 1 || raw.Floor > MaxLevels {
			panic("invalid floor")
		}
		if seen[raw.Floor-1] {
			panic("duplicate floor")
		}
		seen[raw.Floor-1] = true
		minHP, maxHP, minAtk, maxAtk, minDef, maxDef := floorBounds(raw.Floor)
		levels[raw.Floor-1] = LevelSpec{
			Floor:     raw.Floor,
			Title:     defaultText(raw.Title, "Floor "+strconv.Itoa(raw.Floor), MaxTitleLen),
			Narration: defaultText(raw.Narration, "A shadow waits in the dark.", MaxNarrationLen),
			EnemyName: defaultText(raw.EnemyName, "Guardian "+strconv.Itoa(raw.Floor), MaxEnemyNameLen),
			EnemyKind: defaultText(raw.EnemyKind, "golem", MaxEnemyKindLen),
			EnemyHP:   clamp(raw.EnemyHP, minHP, maxHP),
			EnemyAtk:  clamp(raw.EnemyAtk, minAtk, maxAtk),
			EnemyDef:  clamp(raw.EnemyDef, minDef, maxDef),
		}
	}
	for i := 0; i < MaxLevels; i++ {
		if !seen[i] {
			panic("missing floor")
		}
	}
	return levels
}

// roll mixes block height, block time, the hero nonce and the adventure seed.
// It is not secure randomness, but outcomes can only be influenced by
// choosing when to sign, which is acceptable for a game without stakes.
func roll(h *Hero) int {
	h.TurnNonce++
	x := uint64(runtime.ChainHeight()*6364136223846793005 + time.Now().UnixNano()*1442695040888963407 + h.TurnNonce*2862933555777941757)
	for _, c := range h.AdventureSeed {
		x = x*33 + uint64(c)
	}
	x ^= x >> 12
	x ^= x << 25
	x ^= x >> 27
	return int(x % 1000003)
}

func nextIntent(e *Enemy) string {
	if (e.Actions+1)%HeavyEvery == 0 {
		return IntentHeavy
	}
	return IntentStrike
}

func buildEnemy(level LevelSpec) Enemy {
	return Enemy{
		Name:     level.EnemyName,
		Kind:     level.EnemyKind,
		Floor:    level.Floor,
		IsBoss:   level.Floor == MaxLevels,
		HP:       level.EnemyHP,
		MaxHP:    level.EnemyHP,
		Attack:   level.EnemyAtk,
		Defense:  level.EnemyDef,
		RewardXP: 12*level.Floor + level.EnemyHP/4,
		Intent:   IntentStrike,
	}
}

func enemyAttackPower(e *Enemy) int {
	if e.Enraged {
		return e.Attack + e.Attack/4
	}
	return e.Attack
}

// heroStrike computes the damage of an attack or class skill.
func heroStrike(h *Hero, st combatStats, action string, r int) (int, string) {
	crit := r%100 < st.Crit
	power := st.Attack
	if crit {
		power *= 2
	}
	base := maxInt(1, power-h.Enemy.Defense)
	damage := base + r%3
	message := "Attack"
	if action == ActionSkill {
		message = classSkillName(h.Class)
		switch h.Class {
		case ClassWarrior:
			// Shield Bash staggers the enemy and resets its heavy-strike charge.
			damage = base + 8 + r%5
			h.SkillCooldown = 3
			h.Enemy.Actions = 0
			h.Enemy.Intent = nextIntent(&h.Enemy)
			message += " (staggered)"
		case ClassMage:
			// Arcane Blast ignores armor.
			damage = power + 12 + r%5
			h.SkillCooldown = 3
		default:
			// Shadow Strike hits twice through armor.
			damage = power*2 + 4
			h.SkillCooldown = 3
		}
	}
	if crit {
		message += " critical"
	}
	return damage, message
}

func resolveTurn(h *Hero, action string) {
	if h.HP <= 0 {
		panic("hero is down")
	}
	if h.Enemy.HP <= 0 {
		panic("no active enemy")
	}
	st := statsFor(h)
	r := roll(h)
	h.TotalTurns++
	totalTurns++
	h.Defending = false

	switch action {
	case ActionAttack, ActionSkill:
		damage, message := heroStrike(h, st, action, r)
		h.addEvent(message)
		h.Enemy.HP -= damage
		h.addEvent(h.Enemy.Name + " -" + strconv.Itoa(damage))
	case ActionHeal:
		amount := st.MaxHP/5 + 6 + r%5 + st.Heal
		h.HP = minInt(st.MaxHP, h.HP+amount)
		h.SkillCooldown = 5
		h.addEvent("Heal +" + strconv.Itoa(amount))
	case ActionPotion:
		h.Potions--
		amount := st.MaxHP * PotionHealPercent / 100
		h.HP = minInt(st.MaxHP, h.HP+amount)
		h.addEvent("Potion +" + strconv.Itoa(amount))
	case ActionDefend:
		h.Defending = true
		if h.SkillCooldown > 0 {
			h.SkillCooldown--
		}
		h.addEvent("Defend")
	default:
		panic("invalid action")
	}

	if h.SkillCooldown > 0 {
		h.SkillCooldown--
	}

	if h.Enemy.HP <= 0 {
		onEnemyDefeated(h, r)
		return
	}

	if h.Enemy.IsBoss && !h.Enemy.Enraged && h.Enemy.HP*2 <= h.Enemy.MaxHP {
		h.Enemy.Enraged = true
		h.addEvent(h.Enemy.Name + " enrages")
	}
	enemyAct(h, st)
	h.Defending = false
	if h.HP > st.MaxHP {
		h.HP = st.MaxHP
	}
}

func enemyAct(h *Hero, st combatStats) {
	damage := maxInt(1, enemyAttackPower(&h.Enemy)-st.Defense/3+roll(h)%3)
	label := "Hit by " + h.Enemy.Name
	heavy := h.Enemy.Intent == IntentHeavy
	if heavy {
		damage = damage * 9 / 5
		label = h.Enemy.Name + " heavy strike"
	}
	if h.Defending {
		if heavy {
			damage = maxInt(1, damage/4)
		} else {
			damage = maxInt(1, damage*2/5)
		}
		label += " blocked"
	}
	h.HP -= damage
	h.addEvent(label + " -" + strconv.Itoa(damage))
	h.Enemy.Actions++
	h.Enemy.Intent = nextIntent(&h.Enemy)

	if h.HP <= 0 {
		floor := h.CurrentFloor
		h.HP = 0
		h.Deaths++
		h.CurrentFloor = 0
		h.Enemy = Enemy{}
		h.addEvent("Hero fallen")
		totalDeaths++
		chain.Emit("HeroFallen", "hero", h.Address.String(), "floor", strconv.Itoa(floor))
	}
}

func onEnemyDefeated(h *Hero, r int) {
	h.Enemy.HP = 0
	h.Kills++
	totalKills++
	floor := h.Enemy.Floor
	if floor > h.BestFloor {
		h.BestFloor = floor
	}

	hasInventory := getInventory(h.Address) != nil
	reward := 20 + floor*15
	if floor == MaxLevels {
		reward += CampaignBonusGold
	}
	grantGold(h.Address, reward)
	if hasInventory {
		h.addEvent("Gold +" + strconv.Itoa(reward))
	}
	h.gainXP(h.Enemy.RewardXP)
	h.addEvent("Defeated " + h.Enemy.Name)
	chain.Emit("FloorCleared", "hero", h.Address.String(), "floor", strconv.Itoa(floor))

	if h.CurrentFloor == MaxLevels {
		if grantItem(h.Address, "golem-eye") {
			h.addEvent("Loot: " + ItemName("golem-eye"))
		}
		h.CampaignsWon++
		h.CurrentFloor = ClearedFloor
		h.Enemy = Enemy{}
		h.addEvent("Campaign cleared")
		totalCampaigns++
		chain.Emit("CampaignCleared", "hero", h.Address.String(), "wins", strconv.Itoa(h.CampaignsWon))
	} else {
		if hasInventory && (r/7)%100 < LootChancePercent {
			id := lootTable[(r/700)%len(lootTable)]
			if grantItem(h.Address, id) {
				h.addEvent("Loot: " + ItemName(id))
			}
		}
		if (floor == 2 || floor == 4) && h.Potions < MaxPotions {
			h.Potions++
			h.addEvent("Found a potion")
		}
		h.advanceFloor(statsFor(h).MaxHP)
		h.Enemy = buildEnemy(h.Levels[h.CurrentFloor-1])
	}
	h.HP = minInt(h.HP, statsFor(h).MaxHP)
}

func tacticThreshold(tactic string) int {
	switch tactic {
	case TacticAggressive:
		return 25
	case TacticCareful:
		return 55
	}
	return 40
}

// chooseAction is the policy used by FightFloor to auto-resolve a floor.
func chooseAction(h *Hero, st combatStats, tactic string) string {
	hpPct := h.HP * 100 / maxInt(1, st.MaxHP)
	ready := h.SkillCooldown == 0
	if hpPct < tacticThreshold(tactic) {
		if ready {
			return ActionHeal
		}
		if h.Potions > 0 {
			return ActionPotion
		}
	}
	if h.Enemy.Intent == IntentHeavy && tactic != TacticAggressive {
		if h.Class == ClassWarrior && ready {
			return ActionSkill
		}
		if tactic == TacticCareful || hpPct < 70 {
			return ActionDefend
		}
	}
	if ready && (tactic != TacticCareful || hpPct >= 70) {
		return ActionSkill
	}
	return ActionAttack
}
