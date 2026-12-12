package ironcrypt

// gearBonus aggregates the combat bonuses granted by the equipped loadout
// (including upgrade levels) and the starting relic.
type gearBonus struct {
	Attack  int
	Defense int
	HP      int
	Crit    int
	Heal    int
}

func (g *gearBonus) apply(stat string, value int) {
	if value <= 0 {
		return
	}
	switch stat {
	case "str", "mag":
		g.Attack += value
	case "def":
		g.Defense += value
	case "hp":
		g.HP += value
	case "agi":
		g.Crit += value * 3
	case "mp":
		g.Heal += value / 2
	}
}

func gearFor(addr address) gearBonus {
	var g gearBonus
	inv := getInventory(addr)
	if inv == nil {
		return g
	}
	for i := 0; i < 4; i++ {
		spec, ok := itemSpecByID(inv.Loadout[i])
		if !ok {
			continue
		}
		g.apply(spec.BonusStatA, upgradedBonus(spec.BonusValueA, inv.Upgrades[i]))
		g.apply(spec.BonusStatB, upgradedBonus(spec.BonusValueB, inv.Upgrades[i]))
	}
	if relic, ok := relicSpecByID(inv.StartingRelic); ok {
		g.apply(relic.BonusStat, relic.BonusValue)
	}
	return g
}

// combatStats is the hero's effective sheet for one turn.
type combatStats struct {
	Attack  int
	Defense int
	MaxHP   int
	Crit    int
	Heal    int
}

func statsFor(h *Hero) combatStats {
	g := gearFor(h.Address)
	return combatStats{
		Attack:  h.BaseAttack + g.Attack,
		Defense: h.BaseDefense + g.Defense,
		MaxHP:   h.MaxHP + g.HP,
		Crit:    minInt(75, h.CritChance+g.Crit),
		Heal:    g.Heal,
	}
}
