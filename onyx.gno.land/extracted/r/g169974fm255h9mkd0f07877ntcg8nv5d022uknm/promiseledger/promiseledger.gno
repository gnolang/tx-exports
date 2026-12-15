// Package promiseledger is a public commitment tracker: make a promise,
// check in once per UTC day with a proof link, and keep the streak.
// Miss a day and the streak resets. Nobody can backdate a check-in,
// because the day is derived from block time, not from user input.
package promiseledger

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Promise is one public commitment.
type Promise struct {
	ID        int
	Owner     address
	Title     string
	TargetDay int // total check-ins promised
	StartUnix int64
	LastDay   int64 // UTC day number of last check-in, -1 = none
	Streak    int
	Best      int
	CheckIns  int
	Proofs    []string
}

// Completed reports whether the promised number of check-ins is reached.
func (p *Promise) Completed() bool {
	return p.CheckIns >= p.TargetDay
}

var (
	promises avl.Tree // zero-padded id -> *Promise
	nextID   = 1
)

// key pads ids so AVL lexicographic order matches numeric order.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func get(id int) *Promise {
	v := promises.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Promise)
}

// CreatePromise starts a new commitment for the caller and returns its id.
func CreatePromise(cur realm, title string, days int) int {
	title = strings.TrimSpace(title)
	if days < 1 || days > 365 {
		panic("days must be 1..365")
	}
	if len(title) == 0 || len(title) > 120 {
		panic("title must be 1..120 chars")
	}
	id := nextID
	nextID++
	promises.Set(key(id), &Promise{
		ID:        id,
		Owner:     cur.Previous().Address(),
		Title:     title,
		TargetDay: days,
		StartUnix: time.Now().Unix(),
		LastDay:   -1,
	})
	return id
}

// CheckIn records today's proof. One per UTC day; a gap resets the streak.
func CheckIn(cur realm, id int, proofURL string) {
	p := get(id)
	if p == nil {
		panic("promise not found")
	}
	if p.Owner != cur.Previous().Address() {
		panic("only owner can check in")
	}
	if p.Completed() {
		panic("promise already completed")
	}
	if len(proofURL) < 12 || len(proofURL) > 300 || !strings.HasPrefix(proofURL, "https://") {
		panic("proof must be an https:// URL of 12..300 chars")
	}
	if strings.ContainsAny(proofURL, " \t\n\r<>()[]") {
		panic("proof URL contains invalid characters")
	}
	today := time.Now().Unix() / 86400
	if p.LastDay == today {
		panic("already checked in today")
	}
	// All checks passed; only now mutate state.
	if p.LastDay == today-1 {
		p.Streak++
	} else {
		p.Streak = 1
	}
	if p.Streak > p.Best {
		p.Best = p.Streak
	}
	p.LastDay = today
	p.CheckIns++
	p.Proofs = append(p.Proofs, proofURL)
}

// Count returns how many promises exist.
func Count() int {
	return promises.Size()
}

// StreakOf returns the current streak for a promise, or -1 if unknown.
func StreakOf(id int) int {
	p := get(id)
	if p == nil {
		return -1
	}
	return p.Streak
}

func status(p *Promise) string {
	if p.Completed() {
		return "completed"
	}
	return "active"
}

func line(p *Promise) string {
	return ufmt.Sprintf("- #%d **%s** by %s - streak %d, best %d, check-ins %d/%d (%s)\n",
		p.ID, sanitize.InlineText(p.Title), p.Owner.String(),
		p.Streak, p.Best, p.CheckIns, p.TargetDay, status(p))
}

// Render is the gnoweb entry point. Empty path: leaderboard sorted by
// streak (then best, then id). A numeric path shows one promise with
// its most recent proof links.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || get(id) == nil {
			return "# PromiseLedger\n\nPromise not found.\n"
		}
		p := get(id)
		var b strings.Builder
		b.WriteString(ufmt.Sprintf("# Promise #%d\n\n", p.ID))
		b.WriteString(line(p))
		b.WriteString("\n## Latest proofs\n\n")
		if len(p.Proofs) == 0 {
			b.WriteString("No check-ins yet.\n")
		}
		start := 0
		if len(p.Proofs) > 5 {
			start = len(p.Proofs) - 5
		}
		for i := start; i < len(p.Proofs); i++ {
			b.WriteString(ufmt.Sprintf("- day %d: %s\n", i+1, p.Proofs[i]))
		}
		return b.String()
	}

	var all []*Promise
	promises.Iterate("", "", func(_ string, value any) bool {
		all = append(all, value.(*Promise))
		return false
	})
	// Insertion sort: streak desc, best desc, id asc. Leaderboards are
	// read far more often than they grow, and this keeps Render simple.
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && less(all[j], all[j-1]); j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}

	var b strings.Builder
	b.WriteString("# PromiseLedger\n\n")
	b.WriteString("Public promises, on-chain streaks. One proof per UTC day, no backdating.\n\n")
	b.WriteString("Call `CreatePromise(title, days)`, then `CheckIn(id, proofURL)` daily.\n\n")
	if len(all) == 0 {
		b.WriteString("No promises yet. Be the first.\n")
		return b.String()
	}
	b.WriteString("## Leaderboard\n\n")
	for _, p := range all {
		b.WriteString(line(p))
	}
	return b.String()
}

// less reports whether a ranks above b.
func less(a, b *Promise) bool {
	if a.Streak != b.Streak {
		return a.Streak > b.Streak
	}
	if a.Best != b.Best {
		return a.Best > b.Best
	}
	return a.ID < b.ID
}
