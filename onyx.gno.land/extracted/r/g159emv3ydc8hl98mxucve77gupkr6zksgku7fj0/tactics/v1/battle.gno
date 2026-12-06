package tactics

import (
	"crypto/sha256"
	"encoding/binary"
)

// Event kinds in a battle log.
const (
	evRound  = 'r' // a new round starts (Amount = round number)
	evAttack = 'a' // actor hits target for Amount
	evHeal   = 'h' // actor heals target for Amount
	evBuff   = 'b' // actor raises every ally's ATK by Amount
	evDeath  = 'd' // actor falls
)

// Event is one step of a battle. Sides are 0 (challenger, left) and 1 (defender, right).
type Event struct {
	Kind   byte
	Side   int // actor side
	Slot   int // actor slot
	TSide  int // target side
	TSlot  int // target slot (-1 for "all allies")
	Amount int
	HP     int // target HP after the event
	Crit   bool
}

// Result is the full, deterministic outcome of a battle.
type Result struct {
	Winner int // 0 or 1
	Rounds int
	Events []Event
	MaxHP  [2][squadSize]int
	EndHP  [2][squadSize]int
}

const maxRounds = 20

type fighter struct {
	cls, side, slot int
	hp, maxHP       int
	atk, spd        int
}

// rng is a small deterministic generator (splitmix64), seeded from a hash.
type rng struct{ s uint64 }

func newRNG(seed []byte) *rng {
	h := sha256.Sum256(seed)
	return &rng{s: binary.BigEndian.Uint64(h[:8])}
}

func (r *rng) next() uint64 {
	r.s += 0x9E3779B97F4A7C15
	z := r.s
	z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ^ (z >> 27)) * 0x94D049BB133111EB
	return z ^ (z >> 31)
}

// intn returns 0..n-1.
func (r *rng) intn(n int) int { return int(r.next() % uint64(n)) }

// Fight runs a battle between two squads. The same squads and seed always give the
// same result, so a battle can be stored as just its inputs and replayed on demand.
func Fight(a, b []int, seed []byte) Result {
	r := newRNG(seed)
	var f [2][]*fighter
	var res Result
	for side, sq := range [2][]int{a, b} {
		for slot, c := range sq {
			cl := classes[c]
			f[side] = append(f[side], &fighter{cls: c, side: side, slot: slot, hp: cl.HP, maxHP: cl.HP, atk: cl.ATK, spd: cl.SPD})
			res.MaxHP[side][slot] = cl.HP
		}
	}

	for round := 1; round <= maxRounds; round++ {
		res.Rounds = round
		res.Events = append(res.Events, Event{Kind: evRound, Amount: round})
		for _, u := range turnOrder(f, round) {
			if u.hp <= 0 {
				continue // fell earlier this round
			}
			act(u, f, round, r, &res)
			if alive(f[0]) == 0 || alive(f[1]) == 0 {
				break
			}
		}
		if alive(f[0]) == 0 || alive(f[1]) == 0 {
			break
		}
	}

	switch {
	case alive(f[1]) == 0 && alive(f[0]) > 0:
		res.Winner = 0
	case alive(f[0]) == 0:
		res.Winner = 1
	default:
		// Time ran out: the side with more total HP percent left wins; ties go to the defender.
		if hpPercent(f[0]) > hpPercent(f[1]) {
			res.Winner = 0
		} else {
			res.Winner = 1
		}
	}
	for side := 0; side < 2; side++ {
		for _, u := range f[side] {
			if u.hp < 0 {
				u.hp = 0
			}
			res.EndHP[side][u.slot] = u.hp
		}
	}
	return res
}

// turnOrder: faster gnomes act first. Ties alternate between sides each round, then by slot.
func turnOrder(f [2][]*fighter, round int) []*fighter {
	var order []*fighter
	for side := 0; side < 2; side++ {
		for _, u := range f[side] {
			if u.hp > 0 {
				order = append(order, u)
			}
		}
	}
	first := round % 2 // side that wins ties this round
	before := func(x, y *fighter) bool {
		if x.spd != y.spd {
			return x.spd > y.spd
		}
		if x.side != y.side {
			return x.side == first
		}
		return x.slot < y.slot
	}
	for i := 1; i < len(order); i++ { // insertion sort: tiny lists, stable, no imports
		for j := i; j > 0 && before(order[j], order[j-1]); j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	return order
}

func act(u *fighter, f [2][]*fighter, round int, r *rng, res *Result) {
	allies, enemies := f[u.side], f[1-u.side]
	switch u.cls {
	case clsBrewer:
		if t := mostWounded(allies); t != nil {
			heal := 30
			if t.hp+heal > t.maxHP {
				heal = t.maxHP - t.hp
			}
			t.hp += heal
			res.Events = append(res.Events, Event{Kind: evHeal, Side: u.side, Slot: u.slot, TSide: t.side, TSlot: t.slot, Amount: heal, HP: t.hp})
			return
		}
	case clsBard:
		if round <= 3 {
			for _, a := range allies {
				if a.hp > 0 {
					a.atk += 3
				}
			}
			res.Events = append(res.Events, Event{Kind: evBuff, Side: u.side, Slot: u.slot, TSide: u.side, TSlot: -1, Amount: 3})
			return
		}
	}

	var t *fighter
	switch u.cls {
	case clsDartsman:
		t = weakest(enemies)
	case clsPickpocket:
		t = backmost(enemies)
	default:
		t = meleeTarget(enemies)
	}
	if t == nil {
		return
	}
	dmg := u.atk - 2 + r.intn(5)
	crit := r.intn(100) < 12
	if crit {
		dmg = dmg * 3 / 2
	}
	if dmg < 1 {
		dmg = 1
	}
	t.hp -= dmg
	hp := t.hp
	if hp < 0 {
		hp = 0
	}
	res.Events = append(res.Events, Event{Kind: evAttack, Side: u.side, Slot: u.slot, TSide: t.side, TSlot: t.slot, Amount: dmg, HP: hp, Crit: crit})
	if u.cls == clsBrawler {
		u.atk += 1
	}
	if t.hp <= 0 {
		res.Events = append(res.Events, Event{Kind: evDeath, Side: t.side, Slot: t.slot})
	}
}

// meleeTarget: a living Bouncer taunts; otherwise the front-most living gnome.
func meleeTarget(enemies []*fighter) *fighter {
	for _, e := range enemies {
		if e.hp > 0 && e.cls == clsBouncer {
			return e
		}
	}
	for _, e := range enemies {
		if e.hp > 0 {
			return e
		}
	}
	return nil
}

func weakest(enemies []*fighter) *fighter {
	var best *fighter
	for _, e := range enemies {
		if e.hp > 0 && (best == nil || e.hp < best.hp) {
			best = e
		}
	}
	return best
}

func backmost(enemies []*fighter) *fighter {
	for i := len(enemies) - 1; i >= 0; i-- {
		if enemies[i].hp > 0 {
			return enemies[i]
		}
	}
	return nil
}

// mostWounded: the living ally with the lowest HP percent, if it is below 75%.
func mostWounded(allies []*fighter) *fighter {
	var best *fighter
	for _, a := range allies {
		if a.hp <= 0 || a.hp*100 >= a.maxHP*75 {
			continue
		}
		if best == nil || a.hp*best.maxHP < best.hp*a.maxHP {
			best = a
		}
	}
	return best
}

func alive(side []*fighter) int {
	n := 0
	for _, u := range side {
		if u.hp > 0 {
			n++
		}
	}
	return n
}

func hpPercent(side []*fighter) int {
	total := 0
	for _, u := range side {
		if u.hp > 0 {
			total += u.hp * 100 / u.maxHP
		}
	}
	return total
}
