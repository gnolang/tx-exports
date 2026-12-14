package bivr

import "strings"

// TopKeep is how many learners a pool's leaderboard holds.
const TopKeep = 10

// learner is what stays of an account in a pool after its sprints: a new sprint
// never erases it. Each pool keeps its own, so ten-minute demo runs do not
// count among thirty-day ones.
type learner struct {
	owner    address
	sprints  int // sprints started
	finished int // sprints that reached their end
	checkIns int // lessons recorded
	words    int // words in those lessons
	streak   int // lessons since the last missed window, quit or long break
	best     int // the longest streak
	lastAt   int64
}

func (p *plan) learner(who address) *learner {
	if v := p.learners.Get(who.String()); v != nil {
		return v.(*learner)
	}
	return nil
}

// enroll counts a new sprint. The streak goes on only when the last lesson is
// no older than one window.
func (p *plan) enroll(who address, now int64) *learner {
	r := p.learner(who)
	if r == nil {
		r = &learner{owner: who}
		p.learners.Set(who.String(), r)
	}
	r.sprints++
	if now-r.lastAt > p.window {
		r.streak = 0
	}
	return r
}

func (p *plan) lesson(r *learner, words int, now int64) {
	r.checkIns++
	r.words += words
	r.streak++
	if r.streak > r.best {
		r.best = r.streak
	}
	r.lastAt = now
	p.rank(r)
}

// ahead orders the leaderboard. Lessons come first because the cooldown limits
// how fast they grow; the words in them are the learner's own list.
func ahead(a, b *learner) bool {
	if a.checkIns != b.checkIns {
		return a.checkIns > b.checkIns
	}
	return a.best > b.best
}

// rank keeps the leaderboard of a pool. These numbers only grow and only by a
// learner's own lesson, so moving that learner up here keeps the list exact
// without ever reading every learner.
func (p *plan) rank(r *learner) {
	at := -1
	for i, other := range p.top {
		if other == r {
			at = i
			break
		}
	}
	if at < 0 {
		switch {
		case len(p.top) < TopKeep:
			p.top = append(p.top, r)
		case ahead(r, p.top[len(p.top)-1]):
			p.top[len(p.top)-1] = r
		default:
			return
		}
		at = len(p.top) - 1
	}
	for ; at > 0 && ahead(p.top[at], p.top[at-1]); at-- {
		p.top[at], p.top[at-1] = p.top[at-1], p.top[at]
	}
}

// seen is a record as it reads at a moment, with the misses and the end that
// are due but have not been replayed by a call yet.
func (p *plan) seen(r *learner, now int64) learner {
	c := *r
	if s := get(r.owner); s != nil && s.p == p && s.status == StatusActive {
		v := s.at(now)
		if v.misses > s.misses {
			c.streak = 0
		}
		if v.status == StatusActive {
			return c
		}
		if v.status == StatusFinished {
			c.finished++
		}
	}
	if now-c.lastAt > p.window {
		c.streak = 0
	}
	return c
}

func (p *plan) record(r *learner, now int64) string {
	c := p.seen(r, now)
	return obj(
		str("owner", c.owner.String()),
		num("sprints", int64(c.sprints)),
		num("finished", int64(c.finished)),
		num("checkIns", int64(c.checkIns)),
		num("words", int64(c.words)),
		num("streak", int64(c.streak)),
		num("best", int64(c.best)),
	)
}

func wordCount(clean string) int { return strings.Count(clean, ",") + 1 }
