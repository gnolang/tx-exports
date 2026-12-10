package jurytest

import "chain/runtime"

// Payout is one juror seat's outcome in a finalized case.
type Payout struct {
	Juror  address
	Round  int    // 0-based round index
	Vote   int    // 0 = did not reveal
	Result Result // Coherent, Incoherent, Missed, Neutral or Abstained
	Delta  int64  // stake change: reward (> 0), penalty (< 0) or 0
}

// Refund is an appeal fee to send back (appeal abandoned for lack of jurors).
type Refund struct {
	To     address
	Amount int64
}

// Settlement describes what finalizing a case did. Stakes inside the Court
// are already updated; the caller only has to send Refund (if Amount > 0)
// and may record Payouts in its own per-juror statistics.
type Settlement struct {
	CaseID     uint64
	Ruling     int // winning option, 0 = no majority
	Payouts    []Payout
	Refund     Refund
	ToTreasury int64 // pot moved to the treasury (no coherent juror)
}

// Advance moves a case forward when a deadline or condition allows it:
//   - Commit/Reveal phase over: tally the round, then open the appeal
//     window (or finalize if this was the last allowed round);
//   - appeal window over: finalize;
//   - appeal round still not drawn after DrawBlocks: refund the appeal fee
//     and finalize on the previous round.
//
// Anyone may call it. It returns finalized = true and the Settlement when
// the case became Final, and ErrNothingToAdvance if nothing could change.
func (c *Court) Advance(id uint64) (Settlement, bool, error) {
	cs := c.getCase(id)
	if cs == nil {
		return Settlement{}, false, ErrUnknownCase
	}
	now := runtime.ChainHeight()
	switch cs.state {
	case PhaseCommit:
		r := cs.current()
		if !revealOver(r, now) {
			return Settlement{}, false, ErrNothingToAdvance
		}
		tally(r, cs.rank)
		if len(cs.rounds) >= c.cfg.MaxRounds {
			return c.finalize(cs, Refund{}), true, nil
		}
		r.appealEnd = now + c.cfg.AppealBlocks
		cs.state = PhaseAppeal
		return Settlement{}, false, nil
	case PhaseAppeal:
		if now <= cs.current().appealEnd {
			return Settlement{}, false, ErrNothingToAdvance
		}
		return c.finalize(cs, Refund{}), true, nil
	case PhaseOpen:
		if len(cs.rounds) == 0 || now <= cs.drawDeadline {
			return Settlement{}, false, ErrNothingToAdvance
		}
		// The appeal could not be staffed in time: undo it.
		r := cs.current()
		ref := Refund{To: r.appellant, Amount: r.fee}
		cs.fees -= r.fee
		c.escrow -= r.fee
		r.fee = 0
		return c.finalize(cs, ref), true, nil
	}
	return Settlement{}, false, ErrNothingToAdvance
}

// tally counts the revealed votes of r. The winner is the option with
// strictly the most votes; a tie or no votes gives 0.
func tally(r *round, rank int) {
	if rank > 0 {
		tallyRank(r, rank)
		return
	}
	counts := map[int]int{}
	for _, s := range r.seats {
		if counted(s.vote) {
			counts[s.vote]++
		}
	}
	best, bestN, tie := 0, 0, false
	for _, s := range r.seats { // iterate seats, not the map, for a fixed order
		if !counted(s.vote) {
			continue
		}
		n := counts[s.vote]
		if n > bestN {
			best, bestN, tie = s.vote, n, false
		} else if n == bestN && s.vote != best {
			tie = true
		}
	}
	if tie {
		best = 0
	}
	r.winner = best
	r.tallied = true
}

// finalize settles every seat of every round against the last round's
// winner and closes the case.
func (c *Court) finalize(cs *caseData, ref Refund) Settlement {
	ruling := cs.current().winner
	penalty := c.cfg.Penalty()

	pot := cs.reward + cs.fees
	c.escrow -= pot

	set := Settlement{CaseID: cs.id, Ruling: ruling, Refund: ref}
	coherent := 0
	for _, r := range cs.rounds {
		for _, s := range r.seats {
			j := c.getJuror(s.juror)
			var loss int64
			switch {
			case s.vote == 0:
				s.result = ResultMissed
				loss = penalty
				j.stats.Missed++
			case s.vote == VoteAbstain:
				s.result = ResultAbstained
				j.stats.Abstained++
			case ruling == 0:
				s.result = ResultNeutral
				j.stats.Neutral++
			case s.vote == ruling:
				s.result = ResultCoherent
				coherent++
				j.stats.Coherent++
			case isNear(cs, s.vote, ruling):
				s.result = ResultNear
				j.stats.Near++
			default:
				s.result = ResultIncoherent
				loss = penalty
				j.stats.Incoherent++
			}
			j.locked -= c.cfg.LockAmount
			j.stake -= loss
			j.stats.Lost += loss
			j.active = removeID(j.active, cs.id)
			c.totalStake -= loss
			pot += loss
			s.delta = -loss
		}
	}

	if coherent > 0 {
		share := pot / int64(coherent)
		rem := pot % int64(coherent)
		for _, r := range cs.rounds {
			for _, s := range r.seats {
				if s.result != ResultCoherent {
					continue
				}
				gain := share
				if rem > 0 {
					gain++
					rem--
				}
				j := c.getJuror(s.juror)
				j.stake += gain
				j.stats.Won += gain
				c.totalStake += gain
				s.delta = gain
			}
		}
	} else {
		c.treasury += pot
		set.ToTreasury = pot
	}

	for ri, r := range cs.rounds {
		for _, s := range r.seats {
			if c.getJuror(s.juror).stake == 0 {
				c.emptied(s.juror, c.getJuror(s.juror)) // penalties emptied it
			}
			set.Payouts = append(set.Payouts, Payout{
				Juror: s.juror, Round: ri, Vote: s.vote, Result: s.result, Delta: s.delta,
			})
		}
	}
	cs.ruling = ruling
	cs.state = PhaseFinal
	return set
}

func absInt(v int) int {
	if v < 0 {
		return -v
	}
	return v
}

// counted reports whether a revealed vote is for one of the options.
func counted(vote int) bool { return vote > 0 && vote != VoteAbstain }

func removeID(ids []uint64, id uint64) []uint64 {
	for i, v := range ids {
		if v == id {
			return append(ids[:i], ids[i+1:]...)
		}
	}
	return ids
}

// isNear reports whether a vote that is not the ruling is close enough to be
// neither rewarded nor penalized: within tolerance on a score case, one
// adjacent swap away on a ranking case.
func isNear(cs *caseData, vote, ruling int) bool {
	if cs.rank > 0 {
		return RankDistance(cs.rank, vote, ruling) == 1
	}
	return cs.tolerance > 0 && absInt(vote-ruling) <= cs.tolerance
}
