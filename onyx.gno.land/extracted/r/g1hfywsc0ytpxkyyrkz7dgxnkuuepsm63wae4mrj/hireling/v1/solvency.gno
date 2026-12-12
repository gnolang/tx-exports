package hireling

import (
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// selfAddr is this realm's address, read once at init, when the current realm
// is this one. SolvencyJSON is not crossing, so a read at call time would give
// the caller's realm when another realm calls it.
var selfAddr address

func init() {
	selfAddr = unsafe.CurrentRealm().Address()
}

// SolvencyJSON (#101, PRD FR-17) compares what the realm holds with what it
// owes, so anyone can check with one read that every party can be paid.
//
//   - held: the realm's ugnot balance (read-only banker).
//   - owed: claim stakes, profile self-stakes, both voucher pools of every
//     target (the Inactive pool also holds queued voucher unbonds), the voucher
//     rewards not yet harvested, owner unbond entries, claimable balances, the
//     escrow of jobs that are not closed, the deposits of unresolved disputes,
//     and the Treasury.
//
// held can be above owed: reward rounding leaves dust, and coins can be sent to
// the realm outside any call. owed above held would be a bug.
//
// It reads every entry of those collections, so it stops after
// maxSolvencyReads entries and returns "{}" rather than a partial sum.
func SolvencyJSON() string {
	owed, ok := owedTotal(maxSolvencyReads)
	if !ok {
		return "{}"
	}
	var b strings.Builder
	b.WriteString(`{"held":` + strconv.FormatInt(banker.NewReadonlyBanker().GetCoin(selfAddr, "ugnot"), 10))
	writeNum(&b, "owed", owed)
	b.WriteString("}")
	return b.String()
}

// maxSolvencyReads bounds the tree entries one SolvencyJSON reads.
const maxSolvencyReads = 2000

// solvencyScan sums owed amounts while counting the entries it reads.
type solvencyScan struct {
	owed  int64
	reads int
	limit int
}

// read counts one entry and reports whether the scan may go on.
func (s *solvencyScan) read() bool {
	s.reads++
	return s.reads <= s.limit
}

func (s *solvencyScan) add(amount int64) {
	s.owed += amount
}

// owedTotal is the sum described on SolvencyJSON, and false when more than
// limit entries would have to be read.
func owedTotal(limit int) (int64, bool) {
	s := &solvencyScan{limit: limit}
	s.add(treasury)
	stop := false
	claims.Iterate("", "", func(_ string, v any) bool {
		if stop = !s.read(); stop {
			return true
		}
		s.add(v.(*Claim).Stake)
		return false
	})
	if stop {
		return 0, false
	}
	// Self-stake, and the escrow of every accepted job that is not closed
	// (in_progress, delivered, disputed): all of them stay in OpenJobs.
	profiles.Iterate("", "", func(_ string, v any) bool {
		if stop = !s.read(); stop {
			return true
		}
		p := v.(*Profile)
		s.add(p.Self.Stake)
		p.OpenJobs.Iterate("", "", func(_ string, id any) bool {
			if stop = !s.read(); stop {
				return true
			}
			s.add(getJob(id.(uint64)).Price)
			return false
		})
		return stop
	})
	if stop {
		return 0, false
	}
	// Open jobs (not accepted yet). In-progress ones are counted above.
	liveJobs.Iterate("", "", func(_ string, id any) bool {
		if stop = !s.read(); stop {
			return true
		}
		if j := getJob(id.(uint64)); j.Status == JobOpen {
			s.add(j.Price)
		}
		return false
	})
	if stop {
		return 0, false
	}
	openDisputes.Iterate("", "", func(_ string, id any) bool {
		if stop = !s.read(); stop {
			return true
		}
		s.add(mustDispute(id.(uint64)).Deposit)
		return false
	})
	if stop {
		return 0, false
	}
	stakes.Iterate("", "", func(_ string, v any) bool {
		if stop = !s.read(); stop {
			return true
		}
		st := v.(*Stake)
		s.add(st.Active.TotalAmount)
		s.add(st.Inactive.TotalAmount)
		st.positions.Iterate("", "", func(_ string, pv any) bool {
			if stop = !s.read(); stop {
				return true
			}
			pos := pv.(*Position)
			s.add(st.Active.PendingReward(pos.Shares, pos.RewardDebt))
			return false
		})
		return stop
	})
	if stop {
		return 0, false
	}
	// Owner unbond entries hold ugnot; voucher entries hold Inactive shares,
	// already counted in the Inactive pool.
	unbonds.Iterate("", "", func(_ string, v any) bool {
		if stop = !s.read(); stop {
			return true
		}
		v.(*unbondQueue).entries.Iterate("", "", func(_ string, ev any) bool {
			if stop = !s.read(); stop {
				return true
			}
			if e := ev.(*Unbond); e.Owner {
				s.add(e.Amount)
			}
			return false
		})
		return stop
	})
	if stop {
		return 0, false
	}
	balances.Iterate("", "", func(_ string, v any) bool {
		if stop = !s.read(); stop {
			return true
		}
		s.add(v.(int64))
		return false
	})
	if stop {
		return 0, false
	}
	return s.owed, true
}
