package jurytest

import (
	"chain/runtime"
	"encoding/hex"
)

// Phase is the stage of a case.
type Phase int

const (
	PhaseOpen      Phase = iota // waiting for jurors to be drawn (first round or an appeal round)
	PhaseCommit                 // jurors submit hidden votes
	PhaseReveal                 // jurors reveal votes
	PhaseAppeal                 // round tallied; appeal window open
	PhaseFinal                  // settled
	PhaseCancelled              // closed before any draw
)

func (p Phase) String() string {
	switch p {
	case PhaseOpen:
		return "open"
	case PhaseCommit:
		return "commit"
	case PhaseReveal:
		return "reveal"
	case PhaseAppeal:
		return "appeal"
	case PhaseFinal:
		return "final"
	case PhaseCancelled:
		return "cancelled"
	}
	return "unknown"
}

// Result is how one seat ended.
type Result int

const (
	ResultPending    Result = iota // case not final yet
	ResultCoherent                 // voted with the final ruling: rewarded
	ResultIncoherent               // voted against it: penalized
	ResultMissed                   // did not commit or reveal: penalized
	ResultNeutral                  // revealed, but the ruling was "no majority"
	ResultAbstained                // revealed VoteAbstain: no reward, no penalty
	ResultNear                     // within the case tolerance of the ruling: no reward, no penalty
)

func (r Result) String() string {
	switch r {
	case ResultPending:
		return "pending"
	case ResultCoherent:
		return "coherent"
	case ResultIncoherent:
		return "incoherent"
	case ResultMissed:
		return "missed"
	case ResultNeutral:
		return "neutral"
	case ResultAbstained:
		return "abstained"
	case ResultNear:
		return "near"
	}
	return "unknown"
}

// Stats is a juror's running record (aggregates only, no history).
type Stats struct {
	Seats      int   // seats drawn
	Coherent   int   // seats that matched the final ruling
	Incoherent int   // seats that voted against it
	Missed     int   // seats with no reveal
	Neutral    int   // seats in cases with no majority
	Abstained  int   // seats where the juror revealed VoteAbstain
	Near       int   // seats within the case tolerance of the ruling
	Won        int64 // total rewards
	Lost       int64 // total penalties
}

// JurorInfo is a copy of a juror's state.
type JurorInfo struct {
	Address     address
	Stake       int64
	Locked      int64
	Free        int64
	DrawWeight  int64 // free stake that counts in a draw in this block
	Pending     int64 // added stake that does not count in draws yet
	PendingAt   int64 // first height at which Pending counts
	Withdrawing int64 // stake asked to be withdrawn
	WithdrawAt  int64 // first height at which Withdrawing can be taken
	ActiveCases []uint64
	Stats       Stats
}

// SeatInfo is a copy of one seat. Vote is hidden (0) until the round is
// tallied.
type SeatInfo struct {
	Juror     address
	Committed bool
	Revealed  bool
	Vote      int
	Result    Result
	Delta     int64
}

// RoundInfo is a copy of one round.
type RoundInfo struct {
	Index     int
	DrawnAt   int64
	CommitEnd int64
	RevealEnd int64
	AppealEnd int64 // 0 until tallied
	Tallied   bool
	Winner    int   // valid when Tallied; 0 = no majority
	Tally     []int // Tally[v] = votes for option v (index 0 unused); empty until tallied
	Abstained int   // revealed VoteAbstain; 0 until tallied
	Appellant address
	Fee       int64
	Seats     []SeatInfo
}

// CaseInfo is a copy of a case's state as of the current block.
type CaseInfo struct {
	ID           uint64
	Options      int
	Phase        Phase // effective phase at the current height
	NeedsAdvance bool  // Advance would change something now
	CanDraw      bool  // Draw is allowed now (eligible jurors not checked)
	Ruling       int
	Rounds       int
	Reward       int64
	Fees         int64
	CreatedAt    int64
	DrawFrom     int64 // while Open: first height at which Draw is allowed
	DrawDeadline int64
}

// Config returns the Court's rules.
func (c *Court) Config() Config { return c.cfg }

// JurorCount returns the number of jurors in the pool (stake > 0).
func (c *Court) JurorCount() int { return c.staked.Size() }

// RecordCount returns the number of juror records: the pool plus jurors who
// withdrew everything but have a history.
func (c *Court) RecordCount() int { return c.jurors.Size() }

// CaseCount returns the number of cases created (the highest id).
func (c *Court) CaseCount() uint64 { return c.nextID }

// TotalStake returns the sum of all juror stakes.
func (c *Court) TotalStake() int64 { return c.totalStake }

// Escrow returns rewards and appeal fees held for unfinished cases.
func (c *Court) Escrow() int64 { return c.escrow }

// Holdings returns what the realm must hold for the Court to be solvent:
// stakes + escrow + treasury.
func (c *Court) Holdings() int64 { return c.totalStake + c.escrow + c.treasury }

// EntropyPool returns the current (public) entropy pool as hex.
func (c *Court) EntropyPool() string { return hex.EncodeToString(c.pool) }

// DrawPool returns, as hex, the (public) pool value a draw in this block
// would read: the current pool, or an older one with an activation delay.
func (c *Court) DrawPool() string {
	return hex.EncodeToString(c.drawPool(runtime.ChainHeight()))
}

// Juror returns a copy of a juror's state.
func (c *Court) Juror(addr address) (JurorInfo, bool) {
	j := c.getJuror(addr)
	if j == nil {
		return JurorInfo{}, false
	}
	return jurorInfo(addr, j), true
}

// Jurors returns up to limit jurors in address order, starting at offset.
func (c *Court) Jurors(offset, limit int) []JurorInfo {
	var out []JurorInfo
	if offset < 0 || limit <= 0 {
		return out
	}
	c.jurors.IterateByOffset(offset, limit, func(key string, v any) bool {
		out = append(out, jurorInfo(address(key), v.(*juror)))
		return false
	})
	return out
}

func jurorInfo(addr address, j *juror) JurorInfo {
	active := make([]uint64, len(j.active))
	copy(active, j.active)
	now := runtime.ChainHeight()
	info := JurorInfo{
		Address:     addr,
		Stake:       j.stake,
		Locked:      j.locked,
		Free:        j.stake - j.locked,
		DrawWeight:  weight(j, now),
		Withdrawing: j.out,
		WithdrawAt:  j.outAt,
		ActiveCases: active,
		Stats:       j.stats,
	}
	if now < j.freshAt {
		info.Pending, info.PendingAt = j.fresh, j.freshAt
	}
	return info
}

// Case returns a copy of a case's state.
func (c *Court) Case(id uint64) (CaseInfo, bool) {
	cs := c.getCase(id)
	if cs == nil {
		return CaseInfo{}, false
	}
	now := runtime.ChainHeight()
	info := CaseInfo{
		ID:           cs.id,
		Options:      cs.options,
		Phase:        cs.state,
		Ruling:       cs.ruling,
		Rounds:       len(cs.rounds),
		Reward:       cs.reward,
		Fees:         cs.fees,
		CreatedAt:    cs.createdAt,
		DrawDeadline: cs.drawDeadline,
	}
	switch cs.state {
	case PhaseOpen:
		info.DrawFrom = cs.drawAfter + 1
		info.CanDraw = now > cs.drawAfter
		info.NeedsAdvance = len(cs.rounds) > 0 && now > cs.drawDeadline
	case PhaseCommit:
		r := cs.current()
		if commitOver(r, now) {
			info.Phase = PhaseReveal
		}
		info.NeedsAdvance = revealOver(r, now)
	case PhaseAppeal:
		info.NeedsAdvance = now > cs.current().appealEnd
	}
	return info, true
}

// Round returns a copy of round index ri (0-based) of a case.
func (c *Court) Round(id uint64, ri int) (RoundInfo, bool) {
	cs := c.getCase(id)
	if cs == nil || ri < 0 || ri >= len(cs.rounds) {
		return RoundInfo{}, false
	}
	r := cs.rounds[ri]
	info := RoundInfo{
		Index:     ri,
		DrawnAt:   r.drawnAt,
		CommitEnd: r.commitEnd,
		RevealEnd: r.revealEnd,
		AppealEnd: r.appealEnd,
		Tallied:   r.tallied,
		Winner:    r.winner,
		Appellant: r.appellant,
		Fee:       r.fee,
	}
	if r.tallied {
		info.Tally = make([]int, cs.options+1)
	}
	for _, s := range r.seats {
		si := SeatInfo{
			Juror:     s.juror,
			Committed: s.committed,
			Revealed:  s.vote > 0,
			Result:    s.result,
			Delta:     s.delta,
		}
		if r.tallied {
			si.Vote = s.vote
			if counted(s.vote) {
				info.Tally[s.vote]++
			} else if s.vote == VoteAbstain {
				info.Abstained++
			}
		}
		info.Seats = append(info.Seats, si)
	}
	return info, true
}
