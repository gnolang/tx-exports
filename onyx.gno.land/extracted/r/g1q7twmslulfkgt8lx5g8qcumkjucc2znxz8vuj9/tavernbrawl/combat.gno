package tavernbrawl

// Combat rules (pure + deterministic: same inputs => same rounds).
//
//   - The faster hero strikes first; on a speed tie the challenger does.
//   - Heroes alternate swings until one drops to 0 HP or MaxRounds is hit.
//   - Damage = max(1, Attack - Defense/2) + a small random spread (0..Attack/4).
//   - 12% critical-hit chance, crits deal 1.5x damage.
//   - Dodge chance = 2% per point of Speed advantage of the defender
//     (capped at 20%); a dodged swing deals 0.
//   - If MaxRounds is reached, the hero with the higher remaining HP share
//     wins; an exact tie goes to the defender (holding the tavern).
const (
	MaxRounds   = 30
	CritPercent = 12
	MaxDodgePct = 20
)

// Simulate runs a full fight between challenger (index 0) and defender
// (index 1). It touches no global state, so it can be called from Render or
// tests to replay any stored Battle and check it.
func Simulate(a, b Stats, seed uint64) (rounds []Round, winner int) {
	rng := newRNG(seed)
	stats := [2]Stats{a, b}
	hp := [2]int{a.HP, b.HP}

	turn := 0 // challenger first by default
	if b.Speed > a.Speed {
		turn = 1
	}

	for len(rounds) < MaxRounds {
		atk, def := stats[turn], stats[1-turn]
		r := Round{Attacker: turn}

		dodge := (def.Speed - atk.Speed) * 2
		if dodge > MaxDodgePct {
			dodge = MaxDodgePct
		}
		if dodge > 0 && rng.IntN(100) < dodge {
			r.Dodged = true
		} else {
			dmg := atk.Attack - def.Defense/2
			if dmg < 1 {
				dmg = 1
			}
			if spread := atk.Attack / 4; spread > 0 {
				dmg += rng.IntN(spread + 1)
			}
			if rng.IntN(100) < CritPercent {
				r.Crit = true
				dmg = dmg * 3 / 2
			}
			r.Damage = dmg
			hp[1-turn] -= dmg
			if hp[1-turn] < 0 {
				hp[1-turn] = 0
			}
		}
		r.HPLeft = hp
		rounds = append(rounds, r)

		if hp[1-turn] == 0 {
			return rounds, turn
		}
		turn = 1 - turn
	}

	// Timeout: compare remaining HP as a share of max HP (cross-multiplied
	// to stay in integer math). Tie -> defender.
	if hp[0]*b.HP > hp[1]*a.HP {
		return rounds, 0
	}
	return rounds, 1
}

// ratingDelta is a small integer Elo-style adjustment: beating a higher-rated
// hero pays more, beating a lower-rated one pays less. Always in [4, 28].
func ratingDelta(winnerRating, loserRating int) int {
	d := 16 + (loserRating-winnerRating)/25
	if d < 4 {
		d = 4
	}
	if d > 28 {
		d = 28
	}
	return d
}
