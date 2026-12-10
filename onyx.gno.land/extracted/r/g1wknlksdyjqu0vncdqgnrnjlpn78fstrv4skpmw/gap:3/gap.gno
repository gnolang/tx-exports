package gap

// Gap — a booking ledger where the free window is computed, never stored.
//
// A reservation system is a set of half-open intervals [start, end) on one
// resource, and almost every bug in one comes from three choices that look like
// details:
//
//   * the interval must be half-open, so that [0,10) and [10,20) are two
//     bookings and not a conflict. Writing the overlap test as `<=` instead of
//     `<` silently makes back-to-back bookings impossible.
//   * the free window must be computed from the live bookings at the moment it
//     is asked for. A cached free list drifts the first time a booking is
//     cancelled, and then it hands out a window that is already taken.
//   * a cancelled booking must keep its id. Deleting the row shifts every later
//     id, so a caller holding id 7 cancels somebody else's booking.
//
// Everything else — labels, owners, the render — is bookkeeping around those
// three. Each of them has a test that fails when the choice is reversed, and
// each was injected as a defect to prove the test fails.

import (
	"strconv"
)

// MaxSpan bounds a single booking so that Earliest always terminates and the
// scan cannot run past the horizon.
const MaxSpan = int64(1) << 40

// Booking is one row. Live is a tombstone flag: Cancel flips it and never
// removes the row.
type Booking struct {
	ID    int64
	Start int64
	End   int64
	Label string
	By    string
	Live  bool
}

// Book is one resource.
type Book struct {
	Name string
	Rows []Booking
	Next int64
}

var books []Book

func mustBook(b int) {
	if b < 0 || b >= len(books) {
		panic("gap: no such book: " + strconv.Itoa(b))
	}
}

// Open creates a book for one resource. A resource has exactly one book; two
// books for the same name would each think their own bookings were the truth.
func Open(cur realm, name string) int {
	if name == "" {
		panic("gap: empty resource name")
	}
	for i := 0; i < len(books); i++ {
		if books[i].Name == name {
			panic("gap: that resource already has a book")
		}
	}
	books = append(books, Book{Name: name, Next: 1})
	return len(books) - 1
}

// Reserve books [start, end) if it does not overlap a live booking.
//
// The test is the half-open one: a overlaps b iff a.Start < b.End && b.Start <
// a.End. Back-to-back intervals therefore do not overlap.
func Reserve(cur realm, b int, start, end int64, label string) int64 {
	mustBook(b)
	if label == "" {
		panic("gap: empty label")
	}
	if start < 0 {
		panic("gap: negative start")
	}
	if end <= start {
		panic("gap: end must be after start")
	}
	if end > MaxSpan {
		panic("gap: booking runs past the horizon")
	}
	for i := 0; i < len(books[b].Rows); i++ {
		r := books[b].Rows[i]
		if !r.Live {
			continue
		}
		if start < r.End && r.Start < end {
			panic("gap: overlaps booking " + strconv.FormatInt(r.ID, 10))
		}
	}
	id := books[b].Next
	books[b].Next++
	books[b].Rows = append(books[b].Rows, Booking{
		ID: id, Start: start, End: end, Label: label, By: cur.Previous().Address().String(), Live: true})
	return id
}

// Cancel frees a booking. The row stays; only Live flips, so ids never move.
func Cancel(cur realm, b int, id int64) {
	mustBook(b)
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].ID != id {
			continue
		}
		if !books[b].Rows[i].Live {
			panic("gap: booking is already cancelled")
		}
		books[b].Rows[i].Live = false
		return
	}
	panic("gap: no such booking: " + strconv.FormatInt(id, 10))
}

// Earliest returns the smallest s >= 0 such that [s, s+dur) collides with no
// live booking, or -1 if there is no room before the horizon.
//
// It is computed here from the live rows, in start order, and nothing about it
// is stored: a free list would have to be updated by every Reserve and Cancel,
// and the first update that is forgotten hands out a taken window.
func Earliest(b int, dur int64) int64 {
	if b < 0 || b >= len(books) {
		return -1
	}
	if dur <= 0 {
		return -1
	}
	// live rows in start order (insertion sort over an index slice: small n,
	// and a deterministic order matters more than the asymptotics here)
	idx := []int{}
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].Live {
			idx = append(idx, i)
		}
	}
	for i := 1; i < len(idx); i++ {
		for j := i; j > 0 && books[b].Rows[idx[j]].Start < books[b].Rows[idx[j-1]].Start; j-- {
			idx[j], idx[j-1] = idx[j-1], idx[j]
		}
	}
	var s int64 = 0
	for _, i := range idx {
		r := books[b].Rows[i]
		if s+dur <= r.Start {
			return s
		}
		if r.End > s {
			s = r.End
		}
	}
	if s+dur <= MaxSpan {
		return s
	}
	return -1
}

// ---- reads ----------------------------------------------------------------

func BookCount() int { return len(books) }

func NameOf(b int) string {
	if b < 0 || b >= len(books) {
		return ""
	}
	return books[b].Name
}

func BookingCount(b int) int {
	if b < 0 || b >= len(books) {
		return 0
	}
	n := 0
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].Live {
			n++
		}
	}
	return n
}

func find(b int, id int64) int {
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].ID == id {
			return i
		}
	}
	return -1
}

func StartOf(b int, id int64) int64 {
	if b < 0 || b >= len(books) {
		return -1
	}
	i := find(b, id)
	if i < 0 {
		return -1
	}
	return books[b].Rows[i].Start
}

func EndOf(b int, id int64) int64 {
	if b < 0 || b >= len(books) {
		return -1
	}
	i := find(b, id)
	if i < 0 {
		return -1
	}
	return books[b].Rows[i].End
}

func LiveOf(b int, id int64) bool {
	if b < 0 || b >= len(books) {
		return false
	}
	i := find(b, id)
	return i >= 0 && books[b].Rows[i].Live
}

// UnionLength is the measure of the union of the live intervals. It is read-only
// and is what the "sum of durations equals the union" invariant is checked
// against: with no overlap allowed the two must agree exactly, so a booking that
// silently overlaps would show up as a difference.
func UnionLength(b int) int64 {
	if b < 0 || b >= len(books) {
		return 0
	}
	idx := []int{}
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].Live {
			idx = append(idx, i)
		}
	}
	for i := 1; i < len(idx); i++ {
		for j := i; j > 0 && books[b].Rows[idx[j]].Start < books[b].Rows[idx[j-1]].Start; j-- {
			idx[j], idx[j-1] = idx[j-1], idx[j]
		}
	}
	var total, curStart, curEnd int64
	open := false
	for _, i := range idx {
		r := books[b].Rows[i]
		if !open {
			curStart, curEnd, open = r.Start, r.End, true
			continue
		}
		if r.Start <= curEnd {
			if r.End > curEnd {
				curEnd = r.End
			}
			continue
		}
		total += curEnd - curStart
		curStart, curEnd = r.Start, r.End
	}
	if open {
		total += curEnd - curStart
	}
	return total
}

func SumDurations(b int) int64 {
	if b < 0 || b >= len(books) {
		return 0
	}
	var t int64
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].Live {
			t += books[b].Rows[i].End - books[b].Rows[i].Start
		}
	}
	return t
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Gap\n\nA booking ledger where the free window is computed, never stored.\n\n"
	if len(books) == 0 {
		return s + "No books yet.\n"
	}
	for b := 0; b < len(books); b++ {
		s += "## " + books[b].Name + "\n\n"
		s += "| id | start | end | label | live |\n|---|---|---|---|---|\n"
		for i := 0; i < len(books[b].Rows); i++ {
			r := books[b].Rows[i]
			live := "no"
			if r.Live {
				live = "yes"
			}
			s += "| " + strconv.FormatInt(r.ID, 10) + " | " + strconv.FormatInt(r.Start, 10) +
				" | " + strconv.FormatInt(r.End, 10) + " | " + r.Label + " | " + live + " |\n"
		}
		e := Earliest(b, 10)
		s += "\nEarliest window of length 10: " + strconv.FormatInt(e, 10) + "\n"
		s += "Union of live bookings: " + strconv.FormatInt(UnionLength(b), 10) +
			"; sum of durations: " + strconv.FormatInt(SumDurations(b), 10) + "\n\n"
	}
	return s
}
