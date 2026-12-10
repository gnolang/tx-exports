package dontbreakit

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// A person's record comes only from days that are closed, so it never shrinks.
// It belongs to their wallet and stays when they leave a circle. Other realms
// can read it with HasBadge, BadgesOf and BestStreakOf.

type Person struct {
	Name   string
	Days   int // check-ins that counted
	Best   int // longest run of check-ins in one streak
	Wins   int // weekly challenges won
	Badges []earned
}

type earned struct {
	ID     string
	Circle int
	Day    int64
}

type badge struct {
	ID, Name, How string
	Run           int // run of check-ins that earns it, 0 if it is earned another way
}

const (
	comebackRun = 7
	bigCircle   = 5
)

var badges = []badge{
	{"first-day", "First day", "Have one check-in count.", 1},
	{"one-week", "One week", "Reach 7 check-ins in one streak.", 7},
	{"one-month", "One month", "Reach 30 check-ins in one streak.", 30},
	{"hundred", "One hundred", "Reach 100 check-ins in one streak.", 100},
	{"one-year", "One year", "Reach 365 check-ins in one streak.", 365},
	{"comeback", "Comeback", "Lose a streak of 7, then reach 7 again.", 0},
	{"big-circle", "Big circle", "Reach 7 in a circle of 5 or more people.", 0},
	{"challenger", "Challenger", "Win a weekly challenge.", 0},
}

var (
	records    avl.Tree // address -> *Person
	topCircles avl.Tree // padded best streak + "/" + padded id -> *Circle
	topPeople  avl.Tree // padded best run + "/" + address -> address
)

// HasBadge reports whether someone earned a badge, such as "one-week".
func HasBadge(who address, id string) bool {
	p := recordOf(who)
	return p.has(id)
}

// BadgesOf lists the badges someone earned, oldest first.
func BadgesOf(who address) []string {
	var list []string
	for _, e := range recordOf(who).Badges {
		list = append(list, e.ID)
	}
	return list
}

// BestStreakOf returns someone's longest run of check-ins in one streak.
func BestStreakOf(who address) int { return recordOf(who).Best }

// SetName picks the name that others see next to your address.
func SetName(cur realm, name string) {
	me := caller(cur)
	personOf(me).Name = clean(name, maxName, "the name")
	chain.Emit("Named", "who", me.String())
}

func (b badge) fits(c credit) bool {
	switch b.ID {
	case "comeback":
		return c.Comeback
	case "big-circle":
		return c.Run >= 7 && c.Size >= bigCircle
	case "challenger":
		return c.Won
	}
	return c.Run >= b.Run
}

func badgeNamed(id string) badge {
	for _, b := range badges {
		if b.ID == id {
			return b
		}
	}
	panic("no such badge")
}

func (p *Person) has(id string) bool {
	for _, e := range p.Badges {
		if e.ID == id {
			return true
		}
	}
	return false
}

// add puts one check-in that counted on someone's record.
func (p *Person) add(c credit, circle int) {
	p.Days++
	if c.Run > p.Best {
		p.Best = c.Run
	}
	if c.Won {
		p.Wins++
	}
	for _, b := range badges {
		if b.fits(c) && !p.has(b.ID) {
			p.Badges = append(p.Badges, earned{b.ID, circle, c.Day})
		}
	}
}

// personOf returns someone's stored record, and makes one if needed.
func personOf(who address) *Person {
	if v := records.Get(who.String()); v != nil {
		return v.(*Person)
	}
	p := &Person{}
	records.Set(who.String(), p)
	return p
}

// recordOf returns a copy of someone's record that includes days which have closed
// since anyone last used their circles.
func recordOf(who address) Person {
	var p Person
	if v := records.Get(who.String()); v != nil {
		p = *v.(*Person)
		p.Badges = append([]earned{}, p.Badges...)
	}
	for _, c := range circlesOf(who) {
		for _, cr := range c.asOf(c.now()).Credits {
			if cr.Who == who {
				p.add(cr, c.ID)
			}
		}
	}
	return p
}

// save moves what a circle earned to its people, and updates the leaderboards.
func (c *Circle) save() {
	for _, cr := range c.Credits {
		p := personOf(cr.Who)
		best, had := p.Best, len(p.Badges)
		p.add(cr, c.ID)
		for _, e := range p.Badges[had:] {
			chain.Emit("BadgeEarned", "id", strconv.Itoa(c.ID), "who", cr.Who.String(), "badge", e.ID)
		}
		rank(&topPeople, best, p.Best, cr.Who.String(), cr.Who)
	}
	c.Credits = nil
	rank(&topCircles, c.Ranked, c.Best, key(c.ID), c)
	c.Ranked = c.Best
}

// rank moves something to its new place on a leaderboard.
func rank(board *avl.Tree, old, best int, id string, v any) {
	if best == old {
		return
	}
	if old > 0 {
		board.Remove(key(old) + "/" + id)
	}
	board.Set(key(best)+"/"+id, v)
}

func bestCircles(limit int) []*Circle {
	var list []*Circle
	topCircles.ReverseIterateByOffset(0, limit, func(_ string, v any) bool {
		list = append(list, v.(*Circle))
		return false
	})
	return list
}

func bestPeople(limit int) []address {
	var list []address
	topPeople.ReverseIterateByOffset(0, limit, func(_ string, v any) bool {
		list = append(list, v.(address))
		return false
	})
	return list
}
