package allowance

// Allowance — a rolling-window rate limit whose used budget is computed from the
// rows in the window, never from a stored counter.
//
// Three choices decide whether a rate limit holds:
//
//   * the window is half-open and rolling: an entry at height h counts while
//     h > now-window. A window anchored on a fixed epoch (every 10 blocks) lets
//     a caller spend the whole budget twice across the boundary.
//   * the budget is recomputed from the rows on every spend. A counter with a
//     "reset when the window turns" branch is the classic bug: the reset is
//     skipped on the path where nothing else resets it, and the limit then never
//     applies again.
//   * the limit is per address. A global counter lets one caller exhaust
//     everybody's budget, which is a denial of service dressed as a rate limit.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"chain/runtime"
	"strconv"
)

// Entry is one spend.
type Entry struct {
	ID     int64
	Who    string
	Amount int64
	Height int64
}

// Limit is one named budget: amount per window blocks, per address.
type Limit struct {
	Name   string
	Cap    int64
	Window int64
	Rows   []Entry
	Next   int64
}

var limits []Limit

func findL(name string) int {
	for i := 0; i < len(limits); i++ {
		if limits[i].Name == name {
			return i
		}
	}
	return -1
}

func mustL(name string) int {
	i := findL(name)
	if i < 0 {
		panic("allowance: no such limit: " + name)
	}
	return i
}

// Open creates a limit. Cap and window are fixed at creation: a limit whose cap
// can be raised after a spend is not a limit.
func Open(cur realm, name string, cap int64, window int64) {
	if name == "" {
		panic("allowance: empty limit name")
	}
	if findL(name) >= 0 {
		panic("allowance: that limit already exists")
	}
	if cap <= 0 {
		panic("allowance: cap must be positive")
	}
	if window <= 0 {
		panic("allowance: window must be positive")
	}
	limits = append(limits, Limit{Name: name, Cap: cap, Window: window, Next: 1})
}

// usedAt sums the amounts of who's entries that are still inside the window at
// height now. This is the whole mechanism: no counter is stored anywhere.
func usedAt(l int, who string, now int64) int64 {
	var t int64
	for i := 0; i < len(limits[l].Rows); i++ {
		e := limits[l].Rows[i]
		if e.Who != who {
			continue
		}
		if now-e.Height >= limits[l].Window {
			continue
		}
		t += e.Amount
	}
	return t
}

// RemainingAt is the budget who may still spend at height now.
func RemainingAt(name string, who string, now int64) int64 {
	l := findL(name)
	if l < 0 {
		return 0
	}
	left := limits[l].Cap - usedAt(l, who, now)
	if left < 0 {
		return 0
	}
	return left
}

// Spend takes amount from who's budget at the current height. It refuses an
// amount larger than what is left, so the cap holds at every block.
func Spend(cur realm, name string, amount int64) int64 {
	l := mustL(name)
	who := cur.Previous().Address().String()
	now := runtime.ChainHeight()
	if amount <= 0 {
		panic("allowance: amount must be positive")
	}
	if amount > RemainingAt(name, who, now) {
		panic("allowance: over the limit for this window")
	}
	id := limits[l].Next
	limits[l].Next++
	limits[l].Rows = append(limits[l].Rows, Entry{ID: id, Who: who, Amount: amount, Height: now})
	return id
}

// ---- reads -----------------------------------------------------------------

func LimitCount() int { return len(limits) }

func RowCount(name string) int {
	l := findL(name)
	if l < 0 {
		return 0
	}
	return len(limits[l].Rows)
}

func UsedBy(name string, who string) int64 {
	l := findL(name)
	if l < 0 {
		return 0
	}
	return usedAt(l, who, runtime.ChainHeight())
}

func Remaining(name string, who string) int64 {
	return RemainingAt(name, who, runtime.ChainHeight())
}

func CapOf(name string) int64 {
	l := findL(name)
	if l < 0 {
		return 0
	}
	return limits[l].Cap
}

func WindowOf(name string) int64 {
	l := findL(name)
	if l < 0 {
		return 0
	}
	return limits[l].Window
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Allowance\n\nA rolling-window rate limit whose used budget is recomputed from the rows.\n\n"
	if len(limits) == 0 {
		return s + "No limits yet.\n"
	}
	now := runtime.ChainHeight()
	for i := 0; i < len(limits); i++ {
		l := limits[i]
		s += "## " + l.Name + "\n\n"
		s += "cap " + strconv.FormatInt(l.Cap, 10) + " per " + strconv.FormatInt(l.Window, 10) +
			" blocks · now " + strconv.FormatInt(now, 10) + "\n\n"
		s += "| id | who | amount | height | in window |\n|---|---|---|---|---|\n"
		for j := 0; j < len(l.Rows); j++ {
			e := l.Rows[j]
			in := "yes"
			if now-e.Height >= l.Window {
				in = "no"
			}
			s += "| " + strconv.FormatInt(e.ID, 10) + " | " + e.Who + " | " +
				strconv.FormatInt(e.Amount, 10) + " | " + strconv.FormatInt(e.Height, 10) +
				" | " + in + " |\n"
		}
		s += "\n"
	}
	return s
}
