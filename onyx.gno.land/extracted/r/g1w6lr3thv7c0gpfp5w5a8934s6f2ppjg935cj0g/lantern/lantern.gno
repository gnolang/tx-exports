// Package lantern is Lantern Library: a community lending registry on Gno.land.
//
// Neighbours list tools, books and gear; borrowers request; owners approve
// with a loan window measured in blocks; returns close the loan and build
// portable on-chain reputation (completed / late / rating). No coins move —
// this is the trust layer a lending community needs before deposits, and it
// says so plainly. The same state machine is mirrored in ../core.py with
// unit tests, so the rules can be checked without a chain.
//
// Crossing functions take `cur realm` first (interrealm convention) and
// authenticate with cur.IsCurrent() before trusting cur.Previous().
package lantern

import (
	"chain/runtime"
	"strconv"
	"strings"
)

const (
	statusAvailable = 0
	statusRequested = 1
	statusOnLoan    = 2
)

type Item struct {
	ID       int
	Owner    address
	Title    string
	Category string
	Note     string
	Status   int
	Borrower address
	DueAt    int64 // block height
	Loans    int
}

type Rep struct {
	Completed int
	Late      int
	RatingSum int
	Ratings   int
}

var (
	items []*Item
	reps  = map[address]*Rep{}
)

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("lantern: spoofed realm")
	}
	return cur.Previous().Address()
}

func repOf(who address) *Rep {
	r, ok := reps[who]
	if !ok {
		r = &Rep{}
		reps[who] = r
	}
	return r
}

func get(id int) *Item {
	if id < 1 || id > len(items) {
		panic("lantern: unknown item")
	}
	return items[id-1]
}

// ListItem adds an item owned by the caller. Returns its id.
func ListItem(cur realm, title, category, note string) int {
	owner := caller(cur)
	title = strings.TrimSpace(title)
	category = strings.ToLower(strings.TrimSpace(category))
	if len(title) < 3 || len(title) > 80 {
		panic("lantern: title must be 3-80 chars")
	}
	if category == "" {
		panic("lantern: category required")
	}
	if len(note) > 200 {
		note = note[:200]
	}
	it := &Item{ID: len(items) + 1, Owner: owner, Title: title,
		Category: category, Note: note, Status: statusAvailable}
	items = append(items, it)
	return it.ID
}

// Request asks to borrow an available item (not your own).
func Request(cur realm, id int) {
	borrower := caller(cur)
	it := get(id)
	if it.Status != statusAvailable {
		panic("lantern: not available")
	}
	if borrower == it.Owner {
		panic("lantern: owner cannot borrow own item")
	}
	it.Status = statusRequested
	it.Borrower = borrower
}

// Approve is owner-only; loanBlocks is the loan window (1..~60 days of blocks).
func Approve(cur realm, id int, loanBlocks int64) {
	owner := caller(cur)
	it := get(id)
	if owner != it.Owner {
		panic("lantern: only owner approves")
	}
	if it.Status != statusRequested {
		panic("lantern: no pending request")
	}
	if loanBlocks < 1 || loanBlocks > 5184000 {
		panic("lantern: loan window out of range")
	}
	it.Status = statusOnLoan
	it.DueAt = runtime.ChainHeight() + loanBlocks
	it.Loans++
}

// Reject is owner-only and frees the item.
func Reject(cur realm, id int) {
	owner := caller(cur)
	it := get(id)
	if owner != it.Owner {
		panic("lantern: only owner rejects")
	}
	if it.Status != statusRequested {
		panic("lantern: no pending request")
	}
	it.Status = statusAvailable
	it.Borrower = ""
}

// ReturnItem closes the borrower's loan, records lateness against the block
// deadline, and lets the borrower rate the owner (1-5).
func ReturnItem(cur realm, id int, ratingForOwner int) bool {
	borrower := caller(cur)
	it := get(id)
	if it.Status != statusOnLoan || borrower != it.Borrower {
		panic("lantern: not your loan")
	}
	if ratingForOwner < 1 || ratingForOwner > 5 {
		panic("lantern: rating 1-5")
	}
	late := runtime.ChainHeight() > it.DueAt
	r := repOf(borrower)
	r.Completed++
	if late {
		r.Late++
	}
	o := repOf(it.Owner)
	o.RatingSum += ratingForOwner
	o.Ratings++
	it.Status = statusAvailable
	it.Borrower = ""
	it.DueAt = 0
	return late
}

// Stats returns (items, available, onLoan, loansTotal).
func Stats() (int, int, int, int) {
	avail, onLoan, loans := 0, 0, 0
	for _, it := range items {
		if it.Status == statusAvailable {
			avail++
		}
		if it.Status == statusOnLoan {
			onLoan++
		}
		loans += it.Loans
	}
	return len(items), avail, onLoan, loans
}

func statusName(s int) string {
	switch s {
	case statusRequested:
		return "requested"
	case statusOnLoan:
		return "on loan"
	default:
		return "available"
	}
}

// Render is the realm's public page. Path filters by category, e.g. "tools".
func Render(path string) string {
	path = strings.ToLower(strings.TrimSpace(path))
	var b strings.Builder
	b.WriteString("# Lantern Library\n\n")
	b.WriteString("Borrow from neighbours, return on time, build reputation that lives on-chain.\n\n")
	total, avail, onLoan, loans := Stats()
	b.WriteString("Items: " + strconv.Itoa(total) + " · Available: " + strconv.Itoa(avail) +
		" · On loan: " + strconv.Itoa(onLoan) + " · Loans completed or running: " + strconv.Itoa(loans) + "\n\n")
	b.WriteString("| # | Item | Category | Owner | Status | Loans |\n|---|---|---|---|---|---|\n")
	for _, it := range items {
		if path != "" && it.Category != path {
			continue
		}
		b.WriteString("| " + strconv.Itoa(it.ID) + " | " + it.Title + " | " + it.Category +
			" | " + it.Owner.String() + " | " + statusName(it.Status) +
			" | " + strconv.Itoa(it.Loans) + " |\n")
	}
	b.WriteString("\nFilter by category via the render path, e.g. `:tools`. No coins move in this realm; it is a registry + reputation layer.\n")
	return b.String()
}
