package ironcrypt

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"
)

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
		return 16, 24, 3, 5, 0, 1
	case 2:
		return 24, 34, 4, 7, 1, 2
	case 3:
		return 34, 48, 6, 9, 2, 3
	case 4:
		return 46, 64, 8, 11, 3, 4
	default:
		return 64, 88, 10, 14, 4, 6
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
			Title:     defaultText(raw.Title, "Piso "+strconv.Itoa(raw.Floor), MaxTitleLen),
			Narration: defaultText(raw.Narration, "Una sombra aguarda en la oscuridad.", MaxNarrationLen),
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

func roll(h *Hero) int {
	h.TurnNonce++
	x := uint64(runtime.ChainHeight()*6364136223846793005 + time.Now().UnixNano()*1442695040888963407 + h.TurnNonce*2862933555777941757)
	for _, c := range h.AdventureSeed {
		x = x*33 + uint64(c)
	}
	x ^= x >> 12
	x ^= x << 25
	x ^= x >> 27
	return int(x % 1000)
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
	}
}

func resolveTurn(h *Hero, action string) {
	if h.HP <= 0 {
		panic("hero is down")
	}
	if h.Enemy.HP <= 0 {
		panic("no active enemy")
	}

	onCooldown := h.SkillCooldown > 0

	r := roll(h)
	crit := r%100 < h.CritChance
	power := h.effectiveAttack()
	if crit {
		power *= 2
	}
	baseDamage := maxInt(1, power-h.Enemy.Defense)
	damage := baseDamage
	message := ""

	switch action {
	case "attack":
		damage = baseDamage + r%3
		message = "Attack"
	case "skill":
		if onCooldown {
			damage = 0
			message = "Skill on cooldown"
		} else {
			switch h.Class {
			case ClassWarrior:
				damage = baseDamage + 8 + r%5
				h.SkillCooldown = 3
				message = "Shield Bash"
			case ClassMage:
				damage = power + 12 + r%5
				h.SkillCooldown = 4
				message = "Arcane Blast"
			default:
				damage = power*2 + 4
				h.SkillCooldown = 3
				message = "Shadow Strike"
			}
		}
	case "heal":
		if onCooldown {
			damage = 0
			message = "Heal on cooldown"
		} else {
			amount := h.MaxHP/5 + 6 + r%5
			h.HP = minInt(h.MaxHP, h.HP+amount)
			h.SkillCooldown = 5
			message = "Heal " + strconv.Itoa(amount)
			damage = 0
		}
	default:
		damage = baseDamage + r%3
		message = "Attack"
	}

	if h.SkillCooldown > 0 {
		h.SkillCooldown--
	}

	h.addEvent(message)
	if action != "heal" && damage > 0 {
		h.Enemy.HP -= damage
		h.addEvent(h.Enemy.Name + " -" + strconv.Itoa(damage))
	}

	if h.Enemy.HP <= 0 {
		h.Enemy.HP = 0
		hasInventory := getInventory(h.Address) != nil
		reward := 20 + h.Enemy.Floor*15
		grantGold(h.Address, reward)
		if hasInventory {
			h.addEvent("Gold +" + strconv.Itoa(reward))
		}
		h.gainXP(h.Enemy.RewardXP)
		h.addEvent("Defeated " + h.Enemy.Name)
		if h.CurrentFloor == MaxLevels {
			grantItem(h.Address, "golem-eye")
			if hasInventory {
				h.addEvent("Loot: " + ItemName("golem-eye"))
			}
			h.CampaignsWon++
			h.CurrentFloor = ClearedFloor
			h.Enemy = Enemy{}
			h.addEvent("Campaign cleared")
		} else {
			h.advanceFloor()
			h.Enemy = buildEnemy(h.Levels[h.CurrentFloor-1])
		}
		return
	}

	retaliation := maxInt(1, h.Enemy.Attack-h.effectiveDefense()/2+roll(h)%3)
	h.HP -= retaliation
	h.addEvent("Hit by " + h.Enemy.Name + " -" + strconv.Itoa(retaliation))
	if h.HP <= 0 {
		h.HP = 0
		h.Deaths++
		h.CurrentFloor = 0
		h.Enemy = Enemy{}
		h.addEvent("Hero fallen")
	}
}
