package bivr

import (
	"chain"
	"chain/banker"
	"math/bits"
	"strings"
	"time"
)

// scale keeps the reward per unit of weight precise in whole numbers.
const scale uint64 = 1000000000000

// The reward of a pool is shared with an accumulator: acc grows by
// amount/weight each time something is lost or sponsored, and a sprint's share
// is stake*(acc-entryAcc). One addition pays any number of members, and nobody
// earns from what happened before they joined. Divisions round down, so the
// realm can never owe more than it holds.

// reward adds amount to what the running sprints share.
func (p *plan) reward(amount int64) {
	if amount == 0 {
		return
	}
	if p.weight == 0 {
		p.pending += amount // the next sprint to start gets it
		return
	}
	p.acc += mulDiv(uint64(amount), scale, uint64(p.weight))
}

// rewardOthers shares amount among every running sprint but s: nobody gets
// their own penalty back.
func (p *plan) rewardOthers(s *sprint, amount int64) {
	p.weight -= s.stake
	before := p.acc
	p.reward(amount)
	p.weight += s.stake
	s.entryAcc += p.acc - before
}

// accrued is the bonus of a running sprint so far.
func (s *sprint) accrued() int64 {
	return s.carry + int64(mulDiv(uint64(s.stake), s.p.acc-s.entryAcc, scale))
}

// missDue reports whether the running window closes before the sprint ends. If
// it does not, the next thing that happens to the sprint is its end.
func (s *sprint) missDue() bool {
	return s.windowAt+s.p.window < s.endsAt
}

// due is the first second at which something happens to a running sprint. A
// check-in in the last second of a window still counts.
func (s *sprint) due() int64 {
	if s.missDue() {
		return s.windowAt + s.p.window + 1
	}
	return s.endsAt
}

func (s *sprint) queueKey() string {
	t := itoa(s.due())
	return strings.Repeat("0", 19-len(t)) + t + s.owner.String()
}

func (p *plan) push(s *sprint) { p.queue.Set(s.queueKey(), s) }

// drop must be called before windowAt changes, while the key still matches.
func (p *plan) drop(s *sprint) { p.queue.Remove(s.queueKey()) }

func (p *plan) first() *sprint {
	var s *sprint
	p.queue.Iterate("", "", func(_ string, v any) bool {
		s = v.(*sprint)
		return true
	})
	return s
}

// replay applies, oldest first, what came due in this plan. It returns how
// many events it applied and whether some are still left.
func (p *plan) replay(limit int) (int, bool) {
	now := time.Now().Unix()
	for n := 0; ; n++ {
		s := p.first()
		if s == nil || s.due() > now {
			return n, false
		}
		if n == limit {
			return n, true
		}
		p.apply(s)
	}
}

// catchUp makes the plan current before a call changes it. The message names
// the pool: Join also replays the pool of the learner's previous sprint.
func (p *plan) catchUp() {
	if _, behind := p.replay(MaxEvents); behind {
		panic("pool " + p.id + " is behind: call Sync first")
	}
}

// apply takes the next event of one sprint: a missed window or its end.
func (p *plan) apply(s *sprint) {
	at := s.due()
	p.drop(s)
	if !s.missDue() {
		p.finish(s)
		return
	}

	penalty := share(s.stake, PenaltyBps)
	if penalty > s.left {
		penalty = s.left
	}
	s.left -= penalty
	s.misses++
	s.rec.streak = 0
	s.windowAt += p.window
	p.lost += penalty
	p.rewardOthers(s, penalty)
	chain.Emit("Missed", "learner", s.owner.String(), "plan", p.id, "penalty", itoa(penalty))

	if s.left < share(s.stake, FloorBps) {
		p.eliminate(s, at)
		return
	}
	p.push(s)
}

// finish freezes the bonus and takes the sprint out of the pool, so waiting
// to claim earns nothing more.
func (p *plan) finish(s *sprint) {
	s.bonus = s.accrued()
	p.weight -= s.stake
	p.active--
	p.finished++
	s.rec.finished++
	s.status = StatusFinished
	s.closedAt = s.endsAt
	chain.Emit("Finished", "learner", s.owner.String(), "plan", p.id, "bonus", itoa(s.bonus))
}

// eliminate puts a sprint out. What is left of the stake waits for Claim; the
// bonus goes to the others.
func (p *plan) eliminate(s *sprint, at int64) {
	forfeit := s.accrued()
	p.weight -= s.stake
	p.active--
	p.eliminated++
	p.reward(forfeit)
	s.status = StatusEliminated
	s.closedAt = at
	chain.Emit("Eliminated", "learner", s.owner.String(), "plan", p.id, "left", itoa(s.left))
}

// share is bps hundredths of a percent of amount, rounded down.
func share(amount, bps int64) int64 {
	return int64(mulDiv(uint64(amount), uint64(bps), 10000))
}

// mulDiv is a*b/c with a 128 bit product, rounded down.
func mulDiv(a, b, c uint64) uint64 {
	hi, lo := bits.Mul64(a, b)
	q, _ := bits.Div64(hi, lo, c)
	return q
}

// send pays out of the realm. Recipients are the owner of a sprint or the
// treasury, never an address chosen in the call.
func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), to, chain.Coins{{Denom: Denom, Amount: amount}})
}
