package dontbreakit

// The streak rules live in this file. They never read the clock or the caller:
// "today" is always passed in as a day number (days since 1970, UTC).

const (
	Waiting = "waiting" // the friend has not answered yet
	Active  = "active"
	Ended   = "ended"

	shieldEvery = 7 // a shield is earned every 7 shared days
	maxShields  = 2
)

// Pact is one habit shared by two people.
type Pact struct {
	ID      int
	Habit   string
	A, B    address
	Status  string
	EndedBy address

	Yesterday, Today day

	Streak, Best, Shields, Breaks int
	LostStreak                    int    // length of the streak lost most recently
	BrokenBy                      string // "a", "b" or "both"
}

// day is one day of a pact. It counts once both people checked in and confirmed
// each other. Check-ins close at the end of the day, confirmations one day later.
type day struct {
	Num    int64
	A, B   mark
	Closed bool // the day has counted, or was missed
}

// mark is one person's check-in for a day.
type mark struct {
	In        bool
	Note      string
	Confirmed bool // by the friend
}

func (d *day) bothIn() bool { return d.A.In && d.B.In }

// fault says who kept the day from counting.
func (d *day) fault() string {
	a, b := !d.A.In, !d.B.In
	if d.bothIn() {
		// Confirming is the friend's job.
		a, b = !d.B.Confirmed, !d.A.Confirmed
	}
	if a && !b {
		return "a"
	}
	if b && !a {
		return "b"
	}
	return "both"
}

func (p *Pact) has(who address) bool { return who == p.A || who == p.B }

func (p *Pact) friendOf(who address) address {
	if who == p.A {
		return p.B
	}
	return p.A
}

// markOf returns a person's mark for a day.
func (p *Pact) markOf(d *day, who address) *mark {
	if who == p.A {
		return &d.A
	}
	return &d.B
}

// start begins counting. The first shared day is today.
func (p *Pact) start(today int64) {
	p.Status = Active
	p.Yesterday = day{Num: today - 1, Closed: true}
	p.Today = day{Num: today}
}

// settle moves the pact forward to today and applies every day that was missed.
func (p *Pact) settle(today int64) {
	if p.Status != Active || p.Today.Num >= today {
		return
	}
	if !p.Yesterday.Closed {
		p.miss(1, p.Yesterday.fault())
	}
	last := p.Today
	empty := today - last.Num - 1 // full days since then, when nobody came at all
	if !last.Closed && (!last.bothIn() || empty > 0) {
		p.miss(1, last.fault())
		last.Closed = true
	}
	if empty > 0 {
		p.miss(empty, "both")
		last = day{Num: today - 1, Closed: true}
	}
	p.Yesterday = last
	p.Today = day{Num: today}
}

// miss covers missed days with shields if there are enough. Otherwise the streak breaks.
func (p *Pact) miss(days int64, who string) {
	if p.Streak == 0 {
		return
	}
	if days <= int64(p.Shields) {
		p.Shields -= int(days)
		return
	}
	p.Breaks++
	p.LostStreak = p.Streak
	p.BrokenBy = who
	p.Streak = 0
	p.Shields = 0
}

// checkIn records that someone did the habit today.
func (p *Pact) checkIn(who address, note string, today int64) {
	p.mustBeActive(who)
	p.settle(today)
	m := p.markOf(&p.Today, who)
	if m.In {
		panic("you already checked in today")
	}
	m.In = true
	m.Note = note
}

// confirm accepts the friend's open check-ins. It reports whether the streak grew.
func (p *Pact) confirm(who address, today int64) bool {
	p.mustBeActive(who)
	p.settle(today)
	friend := p.friendOf(who)
	found, grew := false, false
	for _, d := range []*day{&p.Yesterday, &p.Today} {
		m := p.markOf(d, friend)
		if d.Closed || !m.In || m.Confirmed {
			continue
		}
		found = true
		m.Confirmed = true
		if d.A.Confirmed && d.B.Confirmed {
			d.Closed = true
			p.grow()
			grew = true
		}
	}
	if !found {
		panic("your friend has nothing for you to confirm")
	}
	return grew
}

func (p *Pact) grow() {
	p.Streak++
	if p.Streak > p.Best {
		p.Best = p.Streak
	}
	if p.Streak%shieldEvery == 0 && p.Shields < maxShields {
		p.Shields++
	}
}

// leave ends the pact. It also covers turning down or taking back an invite.
func (p *Pact) leave(who address) {
	if !p.has(who) {
		panic("you are not part of this pact")
	}
	if p.Status == Ended {
		panic("this pact has already ended")
	}
	p.Status = Ended
	p.EndedBy = who
}

// awaits reports whether someone has an open check-in of their friend to confirm.
func (p *Pact) awaits(who address) bool {
	friend := p.friendOf(who)
	for _, d := range []*day{&p.Yesterday, &p.Today} {
		m := p.markOf(d, friend)
		if !d.Closed && m.In && !m.Confirmed {
			return true
		}
	}
	return false
}

func (p *Pact) mustBeActive(who address) {
	if !p.has(who) {
		panic("you are not part of this pact")
	}
	if p.Status != Active {
		panic("this pact is not active")
	}
}

// asOf returns a copy of the pact as it stands today, without changing it.
func (p *Pact) asOf(today int64) Pact {
	c := *p
	c.settle(today)
	return c
}
