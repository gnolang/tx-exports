// Package hearthstitch is a shared 32x32 pixel cloth that lives entirely
// on-chain. Every wallet may place one stitch per minute; the realm draws
// the cloth as an SVG straight from its own state, keeps a leaderboard and
// colour statistics, and cuts an immutable snapshot of the cloth every UTC day.
package hearthstitch

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Stitcher is the on-chain record of one contributor.
type Stitcher struct {
	Addr    address
	Count   int   // stitches placed, all time
	Last    int64 // unix time of the latest stitch
	First   int64 // unix time of the first stitch
	Streak  int   // consecutive UTC days with at least one stitch
	LastDay int64 // UTC day number of the latest stitch
	Fav     [PaletteSize]int
}

// Snapshot is the cloth as it looked when a UTC day ended.
type Snapshot struct {
	Day      int64  // UTC day number (unix / 86400)
	Cells    string // 1024 hex digits
	Stitches int    // stitches placed during that day
	Hands    int    // distinct wallets that stitched that day
	Total    int    // all-time stitches at the cut
}

var (
	stitchers = avl.NewTree() // address string -> *Stitcher
	top       []address       // leaderboard, sorted by Count desc, max TopSize

	total      int              // all-time stitches
	colorUsed  [PaletteSize]int // all-time stitches per colour
	overwrites int              // stitches that replaced a non-background cell

	snapshots = avl.NewTree() // zero-padded day -> *Snapshot
	curDay    int64           // UTC day the live counters below belong to
	dayCount  int             // stitches placed during curDay
	dayHands  int             // distinct wallets during curDay

	lastX, lastY, lastColor int
	lastBy                  address
)

func init() {
	curDay = today()
	lastX, lastY = -1, -1
}

func today() int64 { return time.Now().Unix() / secondsPerDay }

func dayKey(d int64) string {
	s := strconv.FormatInt(d, 10)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

// Place stitches one cell. x and y are 0..31 (x grows right, y grows down),
// color is a palette index 0..15. Each wallet must wait CooldownSeconds
// between stitches. Returns the caller's all-time stitch count.
func Place(cur realm, x, y, color int) int {
	if x < 0 || x >= Size || y < 0 || y >= Size {
		panic("out of bounds: x and y must be between 0 and 31")
	}
	if color < 0 || color >= PaletteSize {
		panic("unknown color: use a palette index between 0 and 15")
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()

	old := colorAt(rows, x, y)
	if old == color {
		panic("that cell already has this color")
	}

	// All checks that can refuse the stitch come before any state is touched.
	var s *Stitcher
	if v := stitchers.Get(caller.String()); v != nil {
		s = v.(*Stitcher)
		if wait := s.Last + CooldownSeconds - now; wait > 0 {
			panic("needle still cooling: wait " + strconv.FormatInt(wait, 10) + "s")
		}
	} else {
		s = &Stitcher{Addr: caller, First: now, LastDay: -1}
		stitchers.Set(caller.String(), s)
	}

	rollover()

	setCell(x, y, color)
	if old != 0 {
		overwrites++
	}
	total++
	colorUsed[color]++
	dayCount++

	if s.LastDay != curDay {
		dayHands++
		if s.LastDay == curDay-1 {
			s.Streak++
		} else {
			s.Streak = 1
		}
		s.LastDay = curDay
	}
	s.Count++
	s.Last = now
	s.Fav[color]++
	promote(caller, s.Count)

	lastX, lastY, lastColor, lastBy = x, y, color, caller

	chain.Emit("Stitch",
		"by", caller.String(),
		"x", strconv.Itoa(x),
		"y", strconv.Itoa(y),
		"color", strconv.Itoa(color),
	)
	return s.Count
}

// Checkpoint cuts the daily snapshot if a UTC day has ended since the last
// stitch. Anyone may call it; it is also done automatically by Place.
// Returns true when a new snapshot was written.
func Checkpoint(cur realm) bool {
	return rollover()
}

// rollover archives the cloth of the day that just ended. Days in which
// nobody stitched get no snapshot: the cloth did not change.
func rollover() bool {
	d := today()
	if d <= curDay {
		return false
	}
	cut := false
	if dayCount > 0 {
		snapshots.Set(dayKey(curDay), &Snapshot{
			Day:      curDay,
			Cells:    pack(),
			Stitches: dayCount,
			Hands:    dayHands,
			Total:    total,
		})
		chain.Emit("Snapshot", "day", dayLabel(curDay), "stitches", strconv.Itoa(dayCount))
		cut = true
	}
	curDay = d
	dayCount = 0
	dayHands = 0
	return cut
}

// promote keeps `top` sorted after addr reached count stitches.
func promote(addr address, count int) {
	i := -1
	for k, a := range top {
		if a == addr {
			i = k
			break
		}
	}
	if i < 0 {
		if len(top) < TopSize {
			top = append(top, addr)
			i = len(top) - 1
		} else if count > countOf(top[TopSize-1]) {
			top[TopSize-1] = addr
			i = TopSize - 1
		} else {
			return
		}
	}
	for i > 0 && countOf(top[i-1]) < count {
		top[i-1], top[i] = top[i], top[i-1]
		i--
	}
}

func countOf(a address) int {
	v := stitchers.Get(a.String())
	if v == nil {
		return 0
	}
	return v.(*Stitcher).Count
}

// ---- read-only helpers (callable with `gnokey query vm/qeval`) ----

// ColorAt returns the palette index currently shown at (x, y).
func ColorAt(x, y int) int {
	if x < 0 || x >= Size || y < 0 || y >= Size {
		panic("out of bounds: x and y must be between 0 and 31")
	}
	return colorAt(rows, x, y)
}

// TotalStitches returns the all-time number of stitches.
func TotalStitches() int { return total }

// Stitchers returns the number of distinct wallets that ever stitched.
func Stitchers() int { return stitchers.Size() }

// StitchesOf returns how many stitches addr has placed.
func StitchesOf(addr address) int { return countOf(addr) }

// CooldownLeft returns the seconds addr still has to wait (0 = ready).
func CooldownLeft(addr address) int64 {
	v := stitchers.Get(addr.String())
	if v == nil {
		return 0
	}
	if w := v.(*Stitcher).Last + CooldownSeconds - time.Now().Unix(); w > 0 {
		return w
	}
	return 0
}

// TopColor returns the palette index used by the most stitches of all time
// (ties go to the lower index) and that number. (-1, 0) on an empty cloth.
func TopColor() (int, int) {
	best, n := -1, 0
	for i, c := range colorUsed {
		if c > n {
			best, n = i, c
		}
	}
	return best, n
}

// Leaderboard returns the top contributors, best first.
func Leaderboard() []address {
	out := make([]address, len(top))
	copy(out, top)
	return out
}

// SnapshotCount returns how many daily snapshots are archived.
func SnapshotCount() int { return snapshots.Size() }

// SnapshotCells returns the 1024 hex digits of the snapshot for a UTC day
// given as "YYYY-MM-DD", or "" when that day has no snapshot.
func SnapshotCells(day string) string {
	d, ok := parseDay(day)
	if !ok {
		return ""
	}
	v := snapshots.Get(dayKey(d))
	if v == nil {
		return ""
	}
	return v.(*Snapshot).Cells
}

func dayLabel(d int64) string {
	return time.Unix(d*secondsPerDay, 0).UTC().Format("2006-01-02")
}

func parseDay(s string) (int64, bool) {
	t, err := time.Parse("2006-01-02", s)
	if err != nil {
		return 0, false
	}
	return t.Unix() / secondsPerDay, true
}
