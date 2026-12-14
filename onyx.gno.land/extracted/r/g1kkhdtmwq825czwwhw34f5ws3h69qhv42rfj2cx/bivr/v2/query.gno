package bivr

import (
	"strconv"
	"strings"
	"time"
)

// Read functions for clients, answered by one vm/qeval query each. Amounts are
// strings of ugnot, times are unix seconds of block time, and "now" is the
// block time of the answer.

// view is what a sprint looks like at a moment, including the misses and the
// end that are due but have not been replayed by a call yet.
type view struct {
	status   string
	left     int64
	bonus    int64
	misses   int
	windowAt int64
}

func (s *sprint) at(now int64) view {
	v := view{status: s.status, left: s.left, bonus: s.bonus, misses: s.misses, windowAt: s.windowAt}
	if s.status != StatusActive {
		return v
	}
	v.bonus = s.accrued()
	for {
		missed := v.windowAt+s.p.window < s.endsAt
		switch {
		case missed && now > v.windowAt+s.p.window:
			penalty := share(s.stake, PenaltyBps)
			if penalty > v.left {
				penalty = v.left
			}
			v.left -= penalty
			v.misses++
			v.windowAt += s.p.window
			if v.left < share(s.stake, FloorBps) {
				v.status = StatusEliminated
				v.bonus = 0
				return v
			}
		case !missed && now >= s.endsAt:
			v.status = StatusFinished
			return v
		default:
			return v
		}
	}
}

// claimable is what Claim would send to the owner.
func (s *sprint) claimable(v view) int64 {
	if s.claimed || v.status == StatusActive || v.status == StatusQuit {
		return 0
	}
	return v.left + v.bonus - share(v.bonus, BonusFeeBps)
}

// Sprint returns the latest sprint of an account, or null.
func Sprint(account string) string {
	s := get(address(account))
	if s == nil {
		return "null"
	}
	now := time.Now().Unix()
	v := s.at(now)

	opensAt := int64(0)
	if s.checkedAt > 0 {
		opensAt = s.checkedAt + s.p.cooldown
	}
	missAt := int64(0) // no more windows to miss
	if v.status == StatusActive && v.windowAt+s.p.window < s.endsAt {
		missAt = v.windowAt + s.p.window
	}
	log := []string{}
	for _, line := range s.log {
		at, words := logged(line)
		log = append(log, obj(`"at":`+at, str("words", words)))
	}
	return obj(
		str("owner", s.owner.String()),
		str("plan", s.p.id),
		str("status", v.status),
		boolean("claimed", s.claimed),
		coins("stake", s.stake),
		coins("left", v.left),
		coins("bonus", v.bonus),
		coins("claimable", s.claimable(v)),
		coins("payout", s.payout),
		num("startedAt", s.startedAt),
		num("endsAt", s.endsAt),
		num("checkedAt", s.checkedAt),
		num("opensAt", opensAt),
		num("missAt", missAt),
		num("checkIns", int64(s.checkIns)),
		num("misses", int64(v.misses)),
		list("done", s.marks()),
		list("log", log),
		`"record":`+s.p.record(s.rec, now),
		num("now", now),
	)
}

// Leaders returns the leaderboard of a pool, best first.
func Leaders(planID string) string {
	p := mustPlan(planID)
	now := time.Now().Unix()
	rows := []string{}
	for _, r := range p.top {
		rows = append(rows, p.record(r, now))
	}
	return "[" + strings.Join(rows, ",") + "]"
}

// Pools returns both pools with their rules.
func Pools() string {
	return "[" + month.json() + "," + demo.json() + "]"
}

func (p *plan) json() string {
	return obj(
		str("id", p.id),
		str("title", p.title),
		num("length", p.length),
		num("cooldown", p.cooldown),
		num("window", p.window),
		coins("minStake", MinStake),
		coins("maxStake", MaxStake),
		num("penaltyBps", PenaltyBps),
		num("floorBps", FloorBps),
		num("quitFeeBps", QuitFeeBps),
		num("bonusFeeBps", BonusFeeBps),
		coins("staked", p.weight),
		coins("held", p.held),
		coins("lost", p.lost),
		coins("sponsored", p.sponsored),
		coins("pending", p.pending),
		num("active", int64(p.active)),
		num("joined", int64(p.joined)),
		num("finished", int64(p.finished)),
		num("eliminated", int64(p.eliminated)),
		num("quit", int64(p.quit)),
		num("learners", int64(p.learners.Size())),
		num("now", time.Now().Unix()),
	)
}

// The values below are numbers, fixed words, addresses and words that passed
// cleanWords, so none of them needs escaping.

func obj(fields ...string) string { return "{" + strings.Join(fields, ",") + "}" }

func str(k, v string) string { return `"` + k + `":"` + v + `"` }

func num(k string, v int64) string { return `"` + k + `":` + itoa(v) }

func coins(k string, v int64) string { return str(k, itoa(v)) }

func boolean(k string, v bool) string { return `"` + k + `":` + strconv.FormatBool(v) }

func list(k string, items []string) string { return `"` + k + `":[` + strings.Join(items, ",") + `]` }
