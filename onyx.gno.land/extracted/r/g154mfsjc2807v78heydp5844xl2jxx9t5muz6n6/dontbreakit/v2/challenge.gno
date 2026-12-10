package dontbreakit

// Every week has one challenge for all circles. They take turns, so nobody has
// to pick them.

type challenge struct {
	Name, How string
	Goal      int // days in the week that must qualify
}

const (
	perfectWeek = iota
	fullHouse
	earlyBirds
)

const noonSecs = 12 * 3600

var challenges = []challenge{
	{"Perfect week", "Make all 7 days count, without a shield.", 7},
	{"Full house", "Have everyone confirmed on 5 days.", 5},
	{"Early birds", "Have everyone check in before noon on 3 days.", 3},
}

// weekOf numbers the weeks, which start on Monday. Day 0 was a Thursday.
func weekOf(day int64) int64 { return (day + 3) / 7 }

func kindOf(week int64) int { return int(week % int64(len(challenges))) }

// compete counts a closed day for its week's challenge, and reports whether that won it.
func (c *Circle) compete(d *day) bool {
	week := weekOf(d.Num)
	if c.Week != week {
		c.Week, c.Score = week, 0
	}
	kind := kindOf(week)
	if !c.qualifies(kind, d) {
		return false
	}
	c.Score++
	if c.Score != challenges[kind].Goal {
		return false
	}
	c.Wins++
	return true
}

func (c *Circle) qualifies(kind int, d *day) bool {
	if kind == perfectWeek {
		return c.ready(d)
	}
	if len(c.faults(d)) > 0 {
		return false
	}
	if kind == earlyBirds {
		for _, m := range d.Marks {
			if m.Secs >= noonSecs {
				return false
			}
		}
	}
	return true
}

// thisWeek returns the challenge of the week and how many days the circle has.
func (c *Circle) thisWeek(t moment) (challenge, int) {
	week := weekOf(t.Day)
	score := 0
	if c.Week == week {
		score = c.Score
	}
	return challenges[kindOf(week)], score
}
