package tavernbrawl

// combat.gno holds the battle engine. It is pure Gno: no realm state, no
// clock, no randomness the chain does not already fix. Every roll comes from
// a seed the caller builds out of the block height, the fighters' addresses
// and the bout number, so anyone can replay a bout and get the same swings.

import "strconv"

// Combatant is one side of a bout, snapshotted before the first swing.
type Combatant struct {
	Name  string
	MaxHP int
	HP    int
	ATK   int
	DEF   int
	SPD   int
}

// BattleResult is what a bout leaves behind: the blow-by-blow lines, the two
// names, and how many rounds it took.
type BattleResult struct {
	Lines  []string
	Winner string
	Loser  string
	Rounds int
	WinHP  int
}

// dice is a xorshift64 generator. It is not cryptographic and does not need
// to be: the seed is public before the bout, and the point is a fair,
// repeatable roll, not a secret.
type dice struct {
	state uint64
}

// newDice seeds the generator from a string with FNV-1a.
func newDice(seed string) *dice {
	h := fnv1a(seed)
	if h == 0 {
		h = 0x9e3779b97f4a7c15
	}
	return &dice{state: h}
}

// roll returns a number in [0, n). n <= 1 always returns 0.
func (d *dice) roll(n int) int {
	if n <= 1 {
		return 0
	}
	d.state ^= d.state << 13
	d.state ^= d.state >> 7
	d.state ^= d.state << 17
	return int(d.state % uint64(n))
}

// fnv1a is the 64-bit FNV-1a hash, written out so the engine depends on
// nothing but the language.
func fnv1a(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

// battleSeed is the public seed of one bout. Every part is fixed when the
// transaction runs, so the bout can be replayed by anyone.
func battleSeed(height int64, a, b, nonce string) string {
	return strconv.FormatInt(height, 10) + "|" + a + "|" + b + "|" + nonce
}

// fight resolves a bout between two combatants, first to drop the other or
// the higher share of health after 30 rounds. The combatants are taken by
// value: the caller keeps its snapshot.
func fight(a, b Combatant, seed string) BattleResult {
	d := newDice(seed)
	lines := make([]string, 0, 32)

	first, second := &a, &b
	if b.SPD > a.SPD || (b.SPD == a.SPD && d.roll(2) == 1) {
		first, second = &b, &a
	}

	rounds := 0
	for a.HP > 0 && b.HP > 0 && rounds < 30 {
		rounds++
		strike(first, second, rounds, d, &lines)
		if second.HP > 0 {
			strike(second, first, rounds, d, &lines)
		}
	}

	winner, loser := &a, &b
	winHP := a.HP
	switch {
	case b.HP <= 0:
		winner, loser, winHP = &a, &b, a.HP
		if a.HP < 0 {
			winHP = 0
		}
	case a.HP <= 0:
		winner, loser, winHP = &b, &a, b.HP
		if b.HP < 0 {
			winHP = 0
		}
	default:
		// Both still standing: the higher share of health wins, and a true
		// tie is settled by one more public roll.
		left, right := a.HP*b.MaxHP, b.HP*a.MaxHP
		if right > left || (right == left && d.roll(2) == 1) {
			winner, loser, winHP = &b, &a, b.HP
		}
	}

	return BattleResult{
		Lines:  lines,
		Winner: winner.Name,
		Loser:  loser.Name,
		Rounds: rounds,
		WinHP:  winHP,
	}
}

// strike lands one blow and writes the line that records it.
func strike(att, def *Combatant, round int, d *dice, lines *[]string) {
	swing := att.ATK + d.roll(att.ATK/2+1)
	guard := def.DEF / 2
	dmg := swing - guard
	if dmg < 1 {
		dmg = 1
	}
	note := ""
	if d.roll(8) == 0 {
		dmg = dmg * 3 / 2
		note = " — a clean hit!"
	}
	def.HP -= dmg
	if def.HP < 0 {
		def.HP = 0
	}
	*lines = append(*lines, "R"+strconv.Itoa(round)+" · "+att.Name+" hits "+def.Name+
		" for "+strconv.Itoa(dmg)+note+" ("+def.Name+" "+strconv.Itoa(def.HP)+"/"+strconv.Itoa(def.MaxHP)+")")
}
