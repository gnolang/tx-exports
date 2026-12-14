package bureau404

import (
	"strconv"
	"strings"
)

// records.gno holds the Hall of Records, ranks and badges. Everything here
// is bounded: the Hall keeps HallSize rows, a citizen's rank reads at most
// NumPermits files, and the First Ten are credential lookups.

// FirstTenSize is how many early solvers the First Ten lists per permit.
const FirstTenSize = 10

// titles maps permits held to the Bureau's rank (DESIGN_V2 section 3.2).
var titles = [NumPermits + 1]string{
	"Applicant",
	"Licensed Citizen",
	"Certified Nuisance",
	"Senior Loophole Officer",
	"Undersecretary of Technicalities",
	"Deputy Minister of Exceptions",
	"Minister Without Portfolio",
}

// titleFor returns the rank title for a number of permits held.
func titleFor(held int) string {
	if held < 0 {
		held = 0
	}
	if held > NumPermits {
		held = NumPermits
	}
	return titles[held]
}

// hallRow is a decoded Hall of Records row.
type hallRow struct {
	Address address
	Held    int
	Height  int64
}

func encodeHall(r hallRow) string {
	return r.Address.String() + "|" + itoa(r.Held) + "|" + i64toa(r.Height)
}

func decodeHall(s string) (hallRow, bool) {
	f := strings.Split(s, "|")
	if len(f) != 3 {
		return hallRow{}, false
	}
	held, err1 := strconv.Atoi(f[1])
	h, err2 := strconv.ParseInt(f[2], 10, 64)
	if err1 != nil || err2 != nil {
		return hallRow{}, false
	}
	return hallRow{Address: address(f[0]), Held: held, Height: h}, true
}

// ranksBefore reports whether a ranks before b: more permits held, then
// the earlier height.
func ranksBefore(a, b hallRow) bool {
	if a.Held != b.Held {
		return a.Held > b.Held
	}
	return a.Height < b.Height
}

// updateHall records that who now holds held permits, reached at height.
// One pass over at most HallSize rows.
func updateHall(who address, held int, height int64) {
	me := hallRow{Address: who, Held: held, Height: height}
	next := make([]string, 0, HallSize)
	placed := false
	for _, s := range hall {
		r, ok := decodeHall(s)
		if !ok || r.Address == who {
			continue
		}
		if !placed && ranksBefore(me, r) {
			next = append(next, encodeHall(me))
			placed = true
		}
		next = append(next, s)
	}
	if !placed {
		next = append(next, encodeHall(me))
	}
	if len(next) > HallSize {
		next = next[:HallSize]
	}
	hall = next
}

// hallRows returns a decoded copy of the Hall, at most n rows.
func hallRows(n int) []hallRow {
	out := make([]hallRow, 0, n)
	for _, s := range hall {
		if len(out) >= n {
			break
		}
		if r, ok := decodeHall(s); ok {
			out = append(out, r)
		}
	}
	return out
}

// citizenBadges returns the badges of a citizen (DESIGN_V2 section 3.2),
// from at most NumPermits files.
func citizenBadges(who address) []string {
	held, clean, reopened, poolUsed := 0, 0, 0, 0
	for i := range permitIDs {
		app := getApplication(i, who)
		if app == nil {
			continue
		}
		if app.Status == StatusApproved {
			held++
			if app.CleanAppeal {
				clean++
			}
		}
		reopened += app.Reopened
		poolUsed += app.PoolUsed
	}
	var badges []string
	if held > 0 && clean == held {
		badges = append(badges, "Clean Record")
	}
	if reopened > 0 {
		badges = append(badges, "Frequent Filer")
	}
	if poolUsed >= 3 {
		badges = append(badges, "Good Samaritan")
	}
	return badges
}
