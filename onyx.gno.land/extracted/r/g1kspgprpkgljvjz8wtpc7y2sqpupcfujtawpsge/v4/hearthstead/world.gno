// Package hearthstead is a village that every player builds together.
//
// Villagers take daily jobs to gather wood, stone, food and gold, then pour
// them into shared construction sites on the town map. Finished buildings
// boost everyone's work, grow the population and level the town up from a
// hamlet to a city. The realm's Render draws the whole town as an animated
// pixel-art map.
package hearthstead

import (
	"strconv"
	"time"
)

// Resources
const (
	Wood = iota
	Stone
	Food
	Gold
	numRes
)

type Bundle [numRes]int64

var resNames = [numRes]string{"wood", "stone", "food", "gold"}
var resEmoji = [numRes]string{"🪵", "🪨", "🌾", "🪙"}

func resByName(s string) (int, bool) {
	for i, n := range resNames {
		if equalFold(n, s) {
			return i, true
		}
	}
	return 0, false
}

func (b Bundle) Covers(c Bundle) bool {
	for i := 0; i < numRes; i++ {
		if b[i] < c[i] {
			return false
		}
	}
	return true
}

// Minus is what is left of b after taking c away, never below zero.
func (b Bundle) Minus(c Bundle) Bundle {
	var out Bundle
	for r := 0; r < numRes; r++ {
		if b[r] > c[r] {
			out[r] = b[r] - c[r]
		}
	}
	return out
}

func (b Bundle) IsZero() bool {
	for i := 0; i < numRes; i++ {
		if b[i] != 0 {
			return false
		}
	}
	return true
}

func (b Bundle) String() string {
	s := ""
	for i := 0; i < numRes; i++ {
		if b[i] == 0 {
			continue
		}
		if s != "" {
			s += " "
		}
		s += resEmoji[i] + strconv.FormatInt(b[i], 10)
	}
	if s == "" {
		return "nothing"
	}
	return s
}

// Seasons turn every SeasonLength in a cycle shared by the whole town.
const (
	Spring = iota
	Summer
	Autumn
	Winter
	numSeasons
)

const SeasonLength = 3 * 24 * time.Hour

var seasonNames = [numSeasons]string{"Spring", "Summer", "Autumn", "Winter"}

func seasonAt(t time.Time) int {
	return int((t.Unix() / int64(SeasonLength/time.Second)) % numSeasons)
}

func nextSeasonAt(t time.Time) time.Time {
	l := int64(SeasonLength / time.Second)
	return time.Unix((t.Unix()/l+1)*l, 0).UTC()
}

func dayOf(t time.Time) int64 {
	return t.Unix() / 86400
}

func isNight(t time.Time) bool {
	h := t.UTC().Hour()
	return h >= 18 || h < 6
}

func equalFold(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := 0; i < len(a); i++ {
		if lower(a[i]) != lower(b[i]) {
			return false
		}
	}
	return true
}

func lower(c byte) byte {
	if 'A' <= c && c <= 'Z' {
		return c + 'a' - 'A'
	}
	return c
}

func lowerStr(s string) string {
	b := []byte(s)
	for i := range b {
		b[i] = lower(b[i])
	}
	return string(b)
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

// dur prints a duration like "2h 05m" or "45m".
func dur(d time.Duration) string {
	if d < 0 {
		d = 0
	}
	m := int64(d / time.Minute)
	h, m := m/60, m%60
	if h == 0 {
		return i64(m) + "m"
	}
	mm := i64(m)
	if m < 10 {
		mm = "0" + mm
	}
	return i64(h) + "h " + mm + "m"
}
