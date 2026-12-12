// Package genes is the rulebook of Gnodome.
//
// It is a pure package, so once it is on chain nobody can change it: not the
// arena, not a breeder, not the author. Every gnome is judged by the same
// rules for mixing genes, mutating them and fighting.
//
// A genome is 8 bytes. Three genes shape the body, five shape the mind:
//
//	0 HUE    shell colour
//	1 LEGS   4 to 8 legs; more legs win tied bids
//	2 SIZE   big body: bigger tank (70 to 110) but slower recharge (22 to 2 a round)
//	3 AGGRO  how much of its energy it throws into a round
//	4 GUARD  how much it holds back when it is ahead
//	5 MIMIC  how much it copies the rival's last move
//	6 CHAOS  how unpredictable its bids are
//	7 GRIT   how hard it pushes when it is behind
package genes

import (
	"crypto/sha256"
	"strconv"
)

const (
	HUE = iota
	LEGS
	SIZE
	AGGRO
	GUARD
	MIMIC
	CHAOS
	GRIT

	NumGenes = 8
)

// Names of the genes, in order.
var Names = [NumGenes]string{"hue", "legs", "size", "aggro", "guard", "mimic", "chaos", "grit"}

// Genome is the full DNA of a gnome.
type Genome [NumGenes]uint8

// Hex encodes the genome as 16 hex characters.
func (g Genome) Hex() string {
	const digits = "0123456789abcdef"
	out := make([]byte, NumGenes*2)
	for i, b := range g {
		out[i*2] = digits[b>>4]
		out[i*2+1] = digits[b&0x0f]
	}
	return string(out)
}

// ParseHex decodes 16 hex characters into a genome.
func ParseHex(s string) (Genome, error) {
	var g Genome
	if len(s) != NumGenes*2 {
		return g, errorf("genome must be 16 hex characters, got " + strconv.Itoa(len(s)))
	}
	for i := 0; i < NumGenes; i++ {
		v, err := strconv.ParseUint(s[i*2:i*2+2], 16, 8)
		if err != nil {
			return g, errorf("bad hex in genome: " + s)
		}
		g[i] = uint8(v)
	}
	return g, nil
}

// Legs is the number of legs, 4 to 8.
func (g Genome) Legs() int { return 4 + int(g[LEGS])*5/256 }

// Energy is the size of the energy tank, 70 to 110.
func (g Genome) Energy() int { return 70 + int(g[SIZE])*40/255 }

// Regen is the energy recovered after each round, 22 down to 2.
// Big gnomes hit hard early; small ones keep coming back.
func (g Genome) Regen() int { return 22 - int(g[SIZE])*20/255 }

// Hue is the shell colour in degrees, 0 to 359.
func (g Genome) Hue() int { return int(g[HUE]) * 360 / 256 }

// Temper names the strongest mind gene, so people can tell gnomes apart.
func (g Genome) Temper() string {
	tempers := [5]string{"Brawler", "Turtle", "Mirror", "Wildcard", "Comeback"}
	best, bestV := 0, -1
	for i := AGGRO; i <= GRIT; i++ {
		if int(g[i]) > bestV {
			best, bestV = i-AGGRO, int(g[i])
		}
	}
	return tempers[best]
}

// ---------------------------------------------------------------------------
// Deterministic randomness

// Rand is a small deterministic generator. The same seed always gives the
// same numbers, so anyone can replay a birth or a fight and get the same
// result.
type Rand struct{ s uint64 }

// NewRand seeds a generator from any string, through SHA-256.
func NewRand(seed string) *Rand {
	h := sha256.Sum256([]byte(seed))
	var s uint64
	for i := 0; i < 8; i++ {
		s = s<<8 | uint64(h[i])
	}
	if s == 0 {
		s = 0x9e3779b97f4a7c15
	}
	return &Rand{s: s}
}

// Next returns the next 64 random bits (xorshift64*).
func (r *Rand) Next() uint64 {
	r.s ^= r.s >> 12
	r.s ^= r.s << 25
	r.s ^= r.s >> 27
	return r.s * 2685821657736338717
}

// Intn returns a number in [0, n).
func (r *Rand) Intn(n int) int {
	if n <= 0 {
		return 0
	}
	return int(r.Next() % uint64(n))
}

// ---------------------------------------------------------------------------
// Breeding

// Mutation odds: each gene has a 1 in MutateOdds chance of drifting, and a
// 1 in LeapOdds chance of jumping to a brand new value.
const (
	MutateOdds = 6
	LeapOdds   = 48
	DriftMax   = 28
)

// Birth is the result of a breeding.
type Birth struct {
	Child   Genome
	FromA   [NumGenes]bool // gene inherited from parent A (false = parent B or a blend)
	Blended [NumGenes]bool // gene is the average of both parents
	Mutated [NumGenes]bool // gene changed after inheritance
}

// Breed mixes two parents and mutates the child. The seed makes the result
// replayable: the same parents and seed always give the same child.
func Breed(a, b Genome, seed string) Birth {
	r := NewRand("breed:" + seed + ":" + a.Hex() + ":" + b.Hex())
	var out Birth
	for i := 0; i < NumGenes; i++ {
		switch r.Intn(8) {
		case 0, 1, 2:
			out.Child[i] = a[i]
			out.FromA[i] = true
		case 3, 4, 5:
			out.Child[i] = b[i]
		default:
			out.Child[i] = uint8((int(a[i]) + int(b[i]) + 1) / 2)
			out.Blended[i] = true
		}

		if r.Intn(LeapOdds) == 0 {
			out.Child[i] = uint8(r.Intn(256))
			out.Mutated[i] = true
		} else if r.Intn(MutateOdds) == 0 {
			d := r.Intn(DriftMax*2+1) - DriftMax
			if d == 0 {
				d = 1
			}
			out.Child[i] = clamp8(int(out.Child[i]) + d)
			out.Mutated[i] = true
		}
	}
	return out
}

// Random makes a fresh genome from a seed. Used for founders.
func Random(seed string) Genome {
	r := NewRand("founder:" + seed)
	var g Genome
	for i := range g {
		g[i] = uint8(r.Intn(256))
	}
	return g
}

// ---------------------------------------------------------------------------
// The clash

// Clash rules.
const (
	Rounds  = 5
	ToWin   = 3
	MinBid  = 1
	Percent = 100
)

// Round is one exchange of a clash. Both gnomes pay their bid, win or lose.
type Round struct {
	BidA, BidB       int
	EnergyA, EnergyB int // energy after this round, including recharge
	Winner           int // 1 = A, 2 = B, 0 = nobody
	ByLegs           bool
}

// Result is a full clash, ready to replay on screen.
type Result struct {
	Rounds       []Round
	WinsA, WinsB int
	Winner       int // 1 = A, 2 = B, 0 = draw
}

// Clash makes two gnomes fight. Each round both secretly bid energy; the
// higher bid takes the round and both bids are spent. First to 3 rounds wins.
// The genes decide every bid, so the result is fully determined by the two
// genomes and the seed.
func Clash(a, b Genome, seed string) Result {
	r := NewRand("clash:" + seed + ":" + a.Hex() + ":" + b.Hex())
	ea, eb := a.Energy(), b.Energy()
	lastA, lastB := -1, -1
	var res Result

	for round := 0; round < Rounds; round++ {
		if res.WinsA >= ToWin || res.WinsB >= ToWin {
			break
		}
		left := Rounds - round
		bidA := bid(a, ea, left, res.WinsA-res.WinsB, lastB, r)
		bidB := bid(b, eb, left, res.WinsB-res.WinsA, lastA, r)
		ea -= bidA
		eb -= bidB
		if round < Rounds-1 {
			ea = refill(ea, a)
			eb = refill(eb, b)
		}

		rd := Round{BidA: bidA, BidB: bidB, EnergyA: ea, EnergyB: eb}
		switch {
		case bidA > bidB:
			rd.Winner = 1
		case bidB > bidA:
			rd.Winner = 2
		case bidA > 0 && a.Legs() > b.Legs():
			rd.Winner, rd.ByLegs = 1, true
		case bidA > 0 && b.Legs() > a.Legs():
			rd.Winner, rd.ByLegs = 2, true
		}
		if rd.Winner == 1 {
			res.WinsA++
		} else if rd.Winner == 2 {
			res.WinsB++
		}
		res.Rounds = append(res.Rounds, rd)
		lastA, lastB = bidA, bidB
	}

	switch {
	case res.WinsA > res.WinsB:
		res.Winner = 1
	case res.WinsB > res.WinsA:
		res.Winner = 2
	}
	return res
}

// bid is how a gnome decides what to throw into a round.
//
// lead is (my wins - rival wins). rivalLast is the rival's previous bid, or -1.
func bid(g Genome, energy, roundsLeft, lead, rivalLast int, r *Rand) int {
	if energy <= 0 {
		return 0
	}
	// Spread energy across the rounds still to play, then scale by AGGRO:
	// a timid gnome bids half its fair share, a reckless one more than double.
	share := energy / roundsLeft
	b := share * (50 + int(g[AGGRO])*170/255) / Percent

	if lead > 0 {
		b = b * (Percent - int(g[GUARD])*60/255) / Percent
	} else if lead < 0 {
		b = b * (Percent + int(g[GRIT])*90/255) / Percent
	}

	if rivalLast >= 0 {
		m := int(g[MIMIC])
		b = (b*(255-m) + (rivalLast+1)*m) / 255
	}

	if span := b * int(g[CHAOS]) / 255; span > 0 {
		b += r.Intn(span*2+1) - span
	}

	if roundsLeft == 1 {
		b = energy // nothing to save for
	}
	if b < MinBid {
		b = MinBid
	}
	if b > energy {
		b = energy
	}
	return b
}

// ---------------------------------------------------------------------------
// helpers

func refill(e int, g Genome) int {
	e += g.Regen()
	if e > g.Energy() {
		e = g.Energy()
	}
	return e
}

func clamp8(v int) uint8 {
	if v < 0 {
		return 0
	}
	if v > 255 {
		return 255
	}
	return uint8(v)
}

type genesError struct{ msg string }

func (e *genesError) Error() string { return e.msg }

func errorf(msg string) error { return &genesError{msg: msg} }
