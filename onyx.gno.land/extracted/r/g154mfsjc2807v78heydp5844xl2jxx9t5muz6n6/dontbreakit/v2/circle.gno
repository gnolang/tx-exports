package dontbreakit

import "strings"

// The streak rules live in this file. They never read the clock or the caller:
// the time is always passed in as a moment.
//
// A circle keeps two open days, yesterday and today. An open day can still
// change: people check in, confirm each other and settle disputes. When a day
// is two days old it is closed for good, and only then does it change the streak.

const (
	Forming = "forming" // waiting for a second person
	Active  = "active"
	Ended   = "ended"

	minMembers  = 2
	maxMembers  = 8
	shieldEvery = 7 // a shield is earned every 7 days in a row
	maxShields  = 2
	maxLog      = 10 // missed days kept for the circle's page
	maxPast     = 50 // past streaks kept
	maxRecent   = 28 // days kept for the calendar
)

// The state of one person's day.
const (
	absent    = "did not check in"
	pending   = "was not confirmed"
	disputed  = "had a disputed check-in"
	confirmed = "confirmed"
)

// Circle is a group of people who share one habit and one streak.
type Circle struct {
	ID      int
	Habit   string
	Founder address
	Rules   Rules
	Status  string
	Members []member
	Invited []address

	Yesterday, Today day

	Streak, Best, Shields, Breaks int   // up to the last closed day
	Began                         int64 // first day of this streak
	Log                           []miss
	Past                          []run

	Recent string // the last closed days, oldest first, one letter each
	Until  int64  // day of the last letter

	Week        int64 // week that Score is about
	Score, Wins int   // days toward the weekly challenge, and challenges won

	Credits []credit // check-ins that counted and are not on people's records yet
	Ranked  int      // best streak on the leaderboard
}

// The letters of a circle's calendar.
const (
	dayCounted = "c"
	daySaved   = "s"
	dayMissed  = "m"
	dayOff     = "-" // too few people to count
)

// run is a streak that ended.
type run struct {
	From, To int64
	Days     int
}

// credit is one person's check-in on a closed day that counted.
type credit struct {
	Who      address
	Day      int64
	Run      int // their check-ins in this streak so far
	Size     int // people in the circle that day
	Won      bool
	Comeback bool
}

type member struct {
	Who   address
	Since int64 // first day this person counts
	Run   int   // check-ins that counted in this streak
	Fell  bool  // lost a long run, and has not made up for it yet
}

type day struct {
	Num   int64 // days since 1970 in the circle's timezone
	Marks []mark
}

// mark is one person's check-in.
type mark struct {
	Who   address
	Note  string
	Secs  int64 // seconds after midnight, past the end of the day in grace time
	Votes []vote
}

// vote is what another member thinks of a check-in.
type vote struct {
	By     address
	Yes    bool
	Reason string // only for a no
}

// miss explains days that did not count.
type miss struct {
	Day, Days int64
	Faults    []fault
	Shielded  bool
	Lost      int // length of the streak that ended, 0 if a shield saved it
}

type fault struct {
	Who address
	Why string
}

// state counts the votes: a check-in needs a yes, and more yes than no.
func (m *mark) state() string {
	yes, no := 0, 0
	for _, v := range m.Votes {
		if v.Yes {
			yes++
		} else {
			no++
		}
	}
	if no > 0 && no >= yes {
		return disputed
	}
	if yes > 0 {
		return confirmed
	}
	return pending
}

// cast records a vote, replacing an earlier one by the same person.
func (m *mark) cast(v vote) {
	for i := range m.Votes {
		if m.Votes[i].By == v.By {
			m.Votes[i] = v
			return
		}
	}
	m.Votes = append(m.Votes, v)
}

func (m *mark) votedBy(who address) bool {
	for _, v := range m.Votes {
		if v.By == who {
			return true
		}
	}
	return false
}

func (d *day) markOf(who address) *mark {
	for i := range d.Marks {
		if d.Marks[i].Who == who {
			return &d.Marks[i]
		}
	}
	return nil
}

func (d *day) stateOf(who address) string {
	if m := d.markOf(who); m != nil {
		return m.state()
	}
	return absent
}

// roster lists the people who count on a day.
func (c *Circle) roster(d *day) []address {
	var list []address
	for _, m := range c.Members {
		if m.Since <= d.Num {
			list = append(list, m.Who)
		}
	}
	return list
}

// needed says how many people must be confirmed for a day to count.
func (c *Circle) needed(people int) int {
	if n := people - c.Rules.Misses; n > minMembers {
		return n
	}
	return minMembers
}

// exempt days come before the circle had two people. They never count or break anything.
func (c *Circle) exempt(d *day) bool { return len(c.roster(d)) < minMembers }

// ready reports whether enough people are confirmed for the day to count.
func (c *Circle) ready(d *day) bool {
	people := c.roster(d)
	done := 0
	for _, who := range people {
		if d.stateOf(who) == confirmed {
			done++
		}
	}
	return len(people) >= minMembers && done >= c.needed(len(people))
}

// hopeless reports whether yesterday can no longer count: check-ins have closed
// and too few people came.
func (c *Circle) hopeless(t moment) bool {
	people := c.roster(&c.Yesterday)
	if len(people) < minMembers || c.inGrace(t) {
		return false
	}
	came := 0
	for _, who := range people {
		if c.Yesterday.markOf(who) != nil {
			came++
		}
	}
	return came < c.needed(len(people))
}

// inDanger reports whether yesterday does not count yet but still can.
func (c *Circle) inDanger(t moment) bool {
	return !c.exempt(&c.Yesterday) && !c.ready(&c.Yesterday) && !c.hopeless(t)
}

// inGrace reports whether a check-in can still count for yesterday.
func (c *Circle) inGrace(t moment) bool { return t.Secs < int64(c.Rules.Grace)*3600 }

func (c *Circle) faults(d *day) []fault {
	var list []fault
	for _, who := range c.roster(d) {
		if why := d.stateOf(who); why != confirmed {
			list = append(list, fault{who, why})
		}
	}
	return list
}

// settle moves the circle forward to today and closes the days that are over.
func (c *Circle) settle(today int64) {
	if c.Status != Active {
		return
	}
	for i := 0; i < 2 && c.Today.Num < today; i++ {
		c.closeDay(c.Yesterday)
		c.Yesterday = c.Today
		c.Today = day{Num: c.Yesterday.Num + 1}
	}
	// Both open days are empty now, so every day up to the day before yesterday was missed.
	if c.Today.Num < today {
		c.miss(c.Yesterday.Num, today-1-c.Yesterday.Num, c.faults(&c.Yesterday))
		c.Yesterday = day{Num: today - 1}
		c.Today = day{Num: today}
	}
}

func (c *Circle) closeDay(d day) {
	if c.exempt(&d) {
		if c.Recent != "" {
			c.write(dayOff, 1, d.Num)
		}
		return
	}
	won := c.compete(&d)
	if c.ready(&d) {
		c.grow(&d, won)
		return
	}
	c.miss(d.Num, 1, c.faults(&d))
}

func (c *Circle) grow(d *day, won bool) {
	if c.Streak == 0 {
		c.Began = d.Num
	}
	c.Streak++
	c.write(dayCounted, 1, d.Num)
	size := len(c.roster(d))
	for i := range c.Members {
		m := &c.Members[i]
		if m.Since > d.Num || d.stateOf(m.Who) != confirmed {
			continue
		}
		m.Run++
		back := m.Fell && m.Run == comebackRun
		if back {
			m.Fell = false
		}
		c.Credits = append(c.Credits, credit{m.Who, d.Num, m.Run, size, won, back})
	}
	if c.Streak > c.Best {
		c.Best = c.Streak
	}
	if c.Streak%shieldEvery == 0 && c.Shields < maxShields {
		c.Shields++
	}
}

// miss covers missed days with shields if there are enough. Otherwise the streak breaks.
func (c *Circle) miss(first, days int64, faults []fault) {
	last := first + days - 1
	if c.Streak == 0 {
		c.write(dayMissed, days, last)
		return
	}
	m := miss{Day: first, Days: days, Faults: faults}
	if days <= int64(c.Shields) {
		c.Shields -= int(days)
		m.Shielded = true
		c.write(daySaved, days, last)
	} else {
		c.write(dayMissed, days, last)
		c.Past = append(c.Past, run{c.Began, first - 1, c.Streak})
		if len(c.Past) > maxPast {
			c.Past = c.Past[len(c.Past)-maxPast:]
		}
		for i := range c.Members {
			if c.Members[i].Run >= comebackRun {
				c.Members[i].Fell = true
			}
			c.Members[i].Run = 0
		}
		m.Lost = c.Streak
		c.Breaks++
		c.Streak = 0
		c.Shields = 0
	}
	c.Log = append(c.Log, m)
	if len(c.Log) > maxLog {
		c.Log = c.Log[len(c.Log)-maxLog:]
	}
}

// write adds days to the calendar.
func (c *Circle) write(letter string, days, last int64) {
	if days > maxRecent {
		days = maxRecent
	}
	c.Recent += strings.Repeat(letter, int(days))
	if len(c.Recent) > maxRecent {
		c.Recent = c.Recent[len(c.Recent)-maxRecent:]
	}
	c.Until = last
}

// asOf returns a copy of the circle at a moment, without changing it.
func (c *Circle) asOf(t moment) Circle {
	s := *c
	s.Members = append([]member{}, c.Members...)
	s.Log = append([]miss{}, c.Log...)
	s.Past = append([]run{}, c.Past...)
	s.Credits = append([]credit{}, c.Credits...)
	s.settle(t.Day)
	return s
}

// standing returns a copy with the open days counted in, as far as they are decided.
// Its numbers are what people see. They can still change until the days close.
func (c *Circle) standing(t moment) Circle {
	s := c.asOf(t)
	if s.Status != Active {
		return s
	}
	if s.exempt(&s.Yesterday) || s.ready(&s.Yesterday) || s.hopeless(t) {
		s.closeDay(s.Yesterday)
		if s.ready(&s.Today) {
			s.closeDay(s.Today)
		}
	}
	return s
}

func (c *Circle) isMember(who address) bool {
	for _, m := range c.Members {
		if m.Who == who {
			return true
		}
	}
	return false
}

func (c *Circle) isInvited(who address) bool { return indexOf(c.Invited, who) >= 0 }

func (c *Circle) size() int { return len(c.Members) + len(c.Invited) }

// invite adds someone to the guest list.
func (c *Circle) invite(by, friend address) {
	if c.Status == Ended {
		panic("this circle has ended")
	}
	if by != c.Founder {
		panic("only the founder can invite people")
	}
	if !friend.IsValid() {
		panic("that is not a valid wallet address: " + friend.String())
	}
	if c.isMember(friend) || c.isInvited(friend) {
		panic("that person is already in the circle")
	}
	if c.size() >= maxMembers {
		panic("a circle holds 8 people at most")
	}
	c.Invited = append(c.Invited, friend)
}

// join accepts an invite, and with it the circle's rules. The second person starts
// the circle. People who join after that first day start counting the next day.
func (c *Circle) join(who address, t moment) {
	if c.Status == Ended {
		panic("this circle has ended")
	}
	i := indexOf(c.Invited, who)
	if i < 0 {
		panic("you have no open invite to this circle")
	}
	c.settle(t.Day)
	c.Invited = append(append([]address{}, c.Invited[:i]...), c.Invited[i+1:]...)
	if c.Status == Active {
		since := t.Day + 1
		if c.exempt(&c.Yesterday) && c.Streak == 0 {
			since = t.Day // the circle started today as well
		}
		c.Members = append(c.Members, member{Who: who, Since: since})
		return
	}
	c.Members = append(c.Members, member{Who: who})
	for i := range c.Members {
		c.Members[i].Since = t.Day
	}
	c.Status = Active
	c.Yesterday = day{Num: t.Day - 1}
	c.Today = day{Num: t.Day}
}

// leave takes someone out of the circle, or turns down an invite. The circle goes
// on while two people are left.
func (c *Circle) leave(who address, t moment) {
	if i := indexOf(c.Invited, who); i >= 0 {
		c.Invited = append(append([]address{}, c.Invited[:i]...), c.Invited[i+1:]...)
		return
	}
	if !c.isMember(who) {
		panic("you are not in this circle")
	}
	if c.Status == Ended {
		panic("this circle has ended")
	}
	final := c.standing(t)
	c.settle(t.Day)
	var rest []member
	for _, m := range c.Members {
		if m.Who != who {
			rest = append(rest, m)
		}
	}
	if len(rest) < minMembers && c.Status == Active || len(rest) == 0 {
		c.Status = Ended
		c.Streak, c.Best = final.Streak, final.Best
		return // the last members stay on record
	}
	c.Members = rest
	if who == c.Founder {
		c.Founder = rest[0].Who
	}
}

// checkIn records that someone did the habit, and returns the day it counts for.
// It fills in yesterday first if that can still save the day.
func (c *Circle) checkIn(who address, note string, t moment) int64 {
	c.mustTakePart(who)
	c.settle(t.Day)
	d, secs := &c.Today, t.Secs
	if c.owes(who, t) {
		d, secs = &c.Yesterday, t.Secs+86400
	}
	if indexOf(c.roster(d), who) < 0 {
		panic("you joined today, so your first day is tomorrow")
	}
	m := d.markOf(who)
	if m == nil {
		d.Marks = append(d.Marks, mark{Who: who, Note: note, Secs: secs})
		return d.Num
	}
	if m.state() != disputed {
		panic("you already checked in today")
	}
	m.Note, m.Secs, m.Votes = note, secs, nil
	return d.Num
}

// owes reports whether someone can still save yesterday with a check-in: a new one
// in grace time, or at any time today to redo a disputed one.
func (c *Circle) owes(who address, t moment) bool {
	if !c.inDanger(t) || indexOf(c.roster(&c.Yesterday), who) < 0 {
		return false
	}
	switch c.Yesterday.stateOf(who) {
	case absent:
		return c.inGrace(t)
	case disputed:
		return true
	}
	return false
}

// confirm votes yes on someone's check-in, also if it was disputed before.
func (c *Circle) confirm(by, who address, when string, t moment) {
	c.judge(who, when, vote{By: by, Yes: true}, t)
}

// confirmAll votes yes on every open check-in that someone has not voted on yet.
func (c *Circle) confirmAll(by address, t moment) {
	c.mustTakePart(by)
	c.settle(t.Day)
	waiting := c.unjudged(by)
	if len(waiting) == 0 {
		panic("there is nothing left for you to confirm")
	}
	for _, m := range waiting {
		m.cast(vote{By: by, Yes: true})
	}
}

// unjudged lists the open check-ins that someone has not voted on yet.
func (c *Circle) unjudged(by address) []*mark {
	var list []*mark
	for _, d := range []*day{&c.Yesterday, &c.Today} {
		for _, who := range c.roster(d) {
			if m := d.markOf(who); m != nil && who != by && !m.votedBy(by) {
				list = append(list, m)
			}
		}
	}
	return list
}

// dispute votes no on someone's check-in, also if it was confirmed before.
func (c *Circle) dispute(by, who address, when, reason string, t moment) {
	c.judge(who, when, vote{By: by, Reason: reason}, t)
}

func (c *Circle) judge(who address, when string, v vote, t moment) {
	c.mustTakePart(v.By)
	if v.By == who {
		panic("you cannot vote on your own check-in")
	}
	c.settle(t.Day)
	d := &c.Today
	if when == "yesterday" {
		d = &c.Yesterday
	} else if when != "today" {
		panic("the day must be today or yesterday")
	}
	m := d.markOf(who)
	if m == nil {
		panic("there is no check-in on that day")
	}
	m.cast(v)
}

func (c *Circle) mustTakePart(who address) {
	if !c.isMember(who) {
		panic("you are not in this circle")
	}
	if c.Status != Active {
		panic("this circle is not active")
	}
}

func indexOf(list []address, who address) int {
	for i, a := range list {
		if a == who {
			return i
		}
	}
	return -1
}
