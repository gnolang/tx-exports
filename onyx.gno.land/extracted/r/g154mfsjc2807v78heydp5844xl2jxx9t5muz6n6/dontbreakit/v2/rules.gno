package dontbreakit

import (
	"strconv"
	"strings"
)

const (
	maxGrace  = 12
	maxMisses = 3
)

// Rules are agreed when a circle is made. Nothing in this realm can change them later.
type Rules struct {
	Offset int // timezone, in minutes ahead of UTC
	Grace  int // hours after midnight when yesterday can still be checked in
	Misses int // people who may miss a day without breaking it
}

// moment is a point in time in a circle's timezone.
type moment struct {
	Day  int64 // days since 1970
	Secs int64 // seconds since midnight
}

func newRules(timezone string, grace, misses int) Rules {
	if grace < 0 || grace > maxGrace {
		panic("grace must be 0 to 12 hours")
	}
	if misses < 0 || misses > maxMisses {
		panic("misses must be 0 to 3 people")
	}
	return Rules{parseZone(timezone), grace, misses}
}

func (r Rules) at(unix int64) moment {
	local := unix + int64(r.Offset)*60
	return moment{local / 86400, local % 86400}
}

// parseZone reads a timezone such as "+1", "-5", "+5:30" or "UTC+1", in minutes.
func parseZone(s string) int {
	bad := "the timezone must look like +1 or -5:30"
	s = strings.ToUpper(strings.TrimSpace(s))
	s = strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(s, "UTC"), "GMT"))
	if s == "" {
		return 0
	}
	sign := 1
	if s[0] == '-' {
		sign = -1
	}
	if s[0] == '-' || s[0] == '+' {
		s = s[1:]
	}
	h, m := split(s, ":")
	if m == "" {
		m = "0"
	}
	hours, err := strconv.Atoi(h)
	if err != nil || hours < 0 {
		panic(bad)
	}
	minutes, err := strconv.Atoi(m)
	if err != nil || minutes < 0 || minutes > 45 || minutes%15 != 0 {
		panic(bad)
	}
	offset := sign * (hours*60 + minutes)
	if offset < -12*60 || offset > 14*60 {
		panic(bad)
	}
	return offset
}

func (r Rules) zone() string {
	sign, n := "+", r.Offset
	if n == 0 {
		return "UTC"
	}
	if n < 0 {
		sign, n = "-", -n
	}
	out := "UTC" + sign + strconv.Itoa(n/60)
	if n%60 != 0 {
		out += ":" + strconv.Itoa(n%60)
	}
	return out
}
