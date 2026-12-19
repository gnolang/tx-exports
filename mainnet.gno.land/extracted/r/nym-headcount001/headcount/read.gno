package headcount

import "strings"

// The functions in this file only read. Any realm can import Headcount
// and call them, and anyone can call them with a vm/qeval query. They
// return plain values, never pointers into Headcount's state.

// Has reports whether path has been counted at least once.
func Has(path string) bool {
	return getMeter(path) != nil
}

// Realms returns how many realms Headcount is counting.
func Realms() int {
	return realms
}

// Calls returns the number of counted calls of a realm.
func Calls(path string) int64 {
	m := getMeter(path)
	if m == nil {
		return 0
	}
	return m.calls
}

// Users returns the number of distinct users of a realm.
func Users(path string) int64 {
	m := getMeter(path)
	if m == nil {
		return 0
	}
	return m.users
}

// Returning returns the users who called the realm on two or more
// different UTC days. A wallet made to press a button once never
// enters this number.
func Returning(path string) int64 {
	m := getMeter(path)
	if m == nil {
		return 0
	}
	return m.returning
}

// Active returns the distinct users with a call in the last days UTC
// days, today included. Active(path, 1) is today, Active(path, 30) is
// the usual "monthly active users". The result is exact.
func Active(path string, days int) int64 {
	m := getMeter(path)
	if m == nil || days < 1 {
		return 0
	}
	now := today()
	return m.activeBetween(now-int64(days)+1, now)
}

// Seen reports whether user has ever called the realm.
func Seen(path string, user address) bool {
	m := getMeter(path)
	if m == nil {
		return false
	}
	_, ok := m.visitor(user)
	return ok
}

// Visitor returns what Headcount knows about one user of a realm:
// the day of the first and latest call (days since the Unix epoch,
// UTC), the number of different days with a call, and the number of
// calls. ok is false if the user was never counted.
func Visitor(path string, user address) (first, last, days, calls int64, ok bool) {
	m := getMeter(path)
	if m == nil {
		return 0, 0, 0, 0, false
	}
	v, found := m.visitor(user)
	if !found {
		return 0, 0, 0, 0, false
	}
	return v.first, v.last, v.days, v.calls, true
}

// Day returns one UTC day of a realm: calls, users active that day,
// and users seen for the first time that day.
func Day(path string, day int64) (calls, active, fresh int64) {
	m := getMeter(path)
	if m == nil {
		return 0, 0, 0
	}
	d := m.day(day)
	return d.calls, d.active, d.fresh
}

// FirstDay returns the day of a realm's first counted call, and false
// if the realm was never counted.
func FirstDay(path string) (int64, bool) {
	m := getMeter(path)
	if m == nil {
		return 0, false
	}
	return m.firstDay, true
}

// Today returns the current UTC day as Headcount counts it.
func Today() int64 {
	return today()
}

// LabelCalls returns the calls a realm counted under a label with Tag.
func LabelCalls(path, label string) int64 {
	m := getMeter(path)
	if m == nil || !validLabel(label) {
		return 0
	}
	n, _ := m.labelCalls(label)
	return n
}

// Paths returns the paths of counted realms, limit at most, skipping
// the first offset. The order is fixed for a given set of realms but
// has no meaning. The slice is a fresh copy.
func Paths(offset, limit int) []string {
	out := []string{}
	if offset < 0 || limit <= 0 {
		return out
	}
	eachMeter(func(m *meter) {
		if offset > 0 {
			offset--
			return
		}
		if len(out) < limit {
			out = append(out, m.path)
		}
	})
	return out
}

// Person is one user of one realm, as returned by People. Days are
// counted since the Unix epoch, UTC.
type Person struct {
	Address address
	First   int64 // day of the first call
	Last    int64 // day of the latest call
	Days    int64 // different days with a call
	Calls   int64
}

// People returns users of a realm, limit at most, skipping the first
// offset, in the order they are stored. The slice is a fresh copy.
func People(path string, offset, limit int) []Person {
	out := []Person{}
	m := getMeter(path)
	if m == nil || offset < 0 || limit <= 0 {
		return out
	}
	m.eachVisitor(func(addr string, v visitor) bool {
		if offset > 0 {
			offset--
			return false
		}
		out = append(out, Person{Address: address(addr), First: v.first, Last: v.last, Days: v.days, Calls: v.calls})
		return len(out) == limit
	})
	return out
}

// Labels returns the labels a realm has used with Tag, in the order
// they were first used.
func Labels(path string) []string {
	out := []string{}
	m := getMeter(path)
	if m == nil {
		return out
	}
	rest := m.labels
	for rest != "" {
		end := strings.IndexByte(rest, '\n')
		out = append(out, rest[:strings.IndexByte(rest, '=')])
		rest = rest[end+1:]
	}
	return out
}
