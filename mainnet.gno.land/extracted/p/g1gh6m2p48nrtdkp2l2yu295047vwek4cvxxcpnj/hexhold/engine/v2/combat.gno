package engine

// fight resolves a battle between two or more sides at hex tile. It fills in
// each side's Power, Luck and After and returns the winner's index, or -1 when
// the two strongest sides are equal and nobody survives. defense is the
// percentage that terrain and buildings add to the defending side.
func (w *World) fight(sides []Side, tile, defense int, seed []byte, epoch int) int {
	for k := range sides {
		s := &sides[k]
		s.After = Units{}
		s.Luck = minLuck + draw(seed, drawLuck, epoch, tile<<8|s.Player)%luckSpread
		s.Power = w.strength(sides, k) * s.Luck / 100
		if s.Defending {
			s.Power = s.Power * (100 + defense) / 100
		}
	}

	best, second := 0, -1
	for k := 1; k < len(sides); k++ {
		if sides[k].Power > sides[best].Power {
			best, second = k, best
		} else if second < 0 || sides[k].Power > sides[second].Power {
			second = k
		}
	}

	won, runnerUp := sides[best].Power, sides[second].Power
	if won == runnerUp {
		return -1
	}
	// The winner loses the share of its units that matches the runner-up's
	// strength, rounded in the winner's favour.
	for c, n := range sides[best].Before {
		sides[best].After[c] = (n*(won-runnerUp) + won - 1) / won
	}
	return best
}

// strength is the power of side k before luck and defense bonuses: the sum of
// its units' attack (or defense), raised by up to counterPct percent for the
// share of the enemy that each class beats. It is scaled by 100 so that small
// armies lose nothing to integer division.
func (w *World) strength(sides []Side, k int) int {
	var enemy Units
	for j, other := range sides {
		if j == k {
			continue
		}
		for c := 0; c < NumClasses; c++ {
			enemy[c] += other.Before[c]
		}
	}
	enemies := enemy.Total()

	power := 0
	for c, n := range sides[k].Before {
		if n == 0 {
			continue
		}
		unit := w.unitOf(sides[k].Player, c)
		stat := unit.Attack
		if sides[k].Defending {
			stat = unit.Defense
		}
		power += n * stat * (100*enemies + counterPct*enemy[beats(c)]) / enemies
	}
	return power
}

// unitOf is the unit type player p uses for class c. Neutral guards use the
// built-in types, whose ids equal their class.
func (w *World) unitOf(p, c int) UnitType {
	id := c
	if p > 0 {
		id = int(w.data[w.playerOff(p)+offLoadout+c])
	}
	u, _ := w.rules.Unit(id)
	return u
}
