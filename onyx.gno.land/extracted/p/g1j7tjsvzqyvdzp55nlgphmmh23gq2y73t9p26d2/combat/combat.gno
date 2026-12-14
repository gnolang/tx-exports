// Package combat is how gnomes fight once they have some miles on them.
//
// Genes (p/genes) are what a gnome is born with. Stats are what it earns by
// fighting, like stamina from training: they grow with every clash, they make
// the next clash go differently, and they are never inherited. A child starts
// fresh, whatever its parents went through.
//
// With zero stats a clash here is exactly genes.Clash, round for round.
package combat

import "gno.land/p/g1j7tjsvzqyvdzp55nlgphmmh23gq2y73t9p26d2/genes"

// Stat caps.
const (
	MaxStamina  = 40 // extra energy to spend in a clash
	MaxRecovery = 10 // extra energy back after each round
	MaxPower    = 12 // added to every bid when deciding the round, costs nothing
)

// Stats are earned, never inherited.
type Stats struct {
	Stamina  int
	Recovery int
	Power    int
}

// StatsFor is what a record of fights builds. Every fight trains stamina
// (+2) and recovery (+1 every 3 fights). Only wins build power (+1 each).
func StatsFor(fights, wins int) Stats {
	return Stats{
		Stamina:  min(MaxStamina, fights*2),
		Recovery: min(MaxRecovery, fights/3),
		Power:    min(MaxPower, wins),
	}
}

// MaxEnergy is a gnome's energy pool in a clash: its genes plus its stamina.
func MaxEnergy(g genes.Genome, s Stats) int { return g.Energy() + s.Stamina }

// Clash makes two gnomes fight with what they were born with and what they
// have earned. Both bid energy each round and both bids are spent. The round
// goes to the higher bid plus power. First to 3 rounds wins.
func Clash(a, b genes.Genome, sa, sb Stats, seed string) genes.Result {
	r := genes.NewRand("clash:" + seed + ":" + a.Hex() + ":" + b.Hex())
	maxA, maxB := MaxEnergy(a, sa), MaxEnergy(b, sb)
	ea, eb := maxA, maxB
	lastA, lastB := -1, -1
	var res genes.Result

	for round := 0; round < genes.Rounds; round++ {
		if res.WinsA >= genes.ToWin || res.WinsB >= genes.ToWin {
			break
		}
		left := genes.Rounds - round
		bidA := bid(a, ea, left, res.WinsA-res.WinsB, lastB, r)
		bidB := bid(b, eb, left, res.WinsB-res.WinsA, lastA, r)
		ea -= bidA
		eb -= bidB
		if round < genes.Rounds-1 {
			ea = min(maxA, ea+a.Regen()+sa.Recovery)
			eb = min(maxB, eb+b.Regen()+sb.Recovery)
		}

		hitA, hitB := bidA+sa.Power, bidB+sb.Power
		rd := genes.Round{BidA: bidA, BidB: bidB, EnergyA: ea, EnergyB: eb}
		switch {
		case hitA > hitB:
			rd.Winner = 1
		case hitB > hitA:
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

// bid is the same bidding instinct as p/genes: the genes decide it.
func bid(g genes.Genome, energy, roundsLeft, lead, rivalLast int, r *genes.Rand) int {
	if energy <= 0 {
		return 0
	}
	share := energy / roundsLeft
	b := share * (50 + int(g[genes.AGGRO])*170/255) / genes.Percent
	if lead > 0 {
		b = b * (genes.Percent - int(g[genes.GUARD])*60/255) / genes.Percent
	} else if lead < 0 {
		b = b * (genes.Percent + int(g[genes.GRIT])*90/255) / genes.Percent
	}
	if rivalLast >= 0 {
		m := int(g[genes.MIMIC])
		b = (b*(255-m) + (rivalLast+1)*m) / 255
	}
	if span := b * int(g[genes.CHAOS]) / 255; span > 0 {
		b += r.Intn(span*2+1) - span
	}
	if roundsLeft == 1 {
		b = energy
	}
	if b < genes.MinBid {
		b = genes.MinBid
	}
	if b > energy {
		b = energy
	}
	return b
}

func min(x, y int) int {
	if x < y {
		return x
	}
	return y
}
