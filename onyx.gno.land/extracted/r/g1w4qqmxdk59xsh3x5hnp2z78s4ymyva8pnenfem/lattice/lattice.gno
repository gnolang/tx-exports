package lattice

// Lattice — multilateral netting: obligations between pairs are recorded, and
// the settlement is the smallest set of transfers that discharges all of them.
//
// Three choices decide whether netting is actually netting:
//
//   * the net position must be derived from the rows on every read. A running
//     total kept by both writers drifts the moment one write is retried, and the
//     drift shows up as a settlement that does not discharge the obligations.
//   * the transfer set must be computed greedily over net creditors and net
//     debtors, largest first. Pairwise settlement of every recorded obligation
//     is the trivial answer and it moves the gross amount instead of the net one
//     — the entire point of a clearing house is that the gross is not what gets
//     paid.
//   * a settled obligation must be marked, not deleted. Deleting rows changes
//     nothing about net positions, but it destroys the audit trail that says the
//     gross was discharged.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"strconv"
)

// Obligation is one recorded debt: From owes To amount.
type Obligation struct {
	ID     int64
	From   string
	To     string
	Amount int64
	Paid   bool
}

// Book is one clearing book.
type Book struct {
	Name string
	Rows []Obligation
	Next int64
}

var books []Book

func findB(name string) int {
	for i := 0; i < len(books); i++ {
		if books[i].Name == name {
			return i
		}
	}
	return -1
}

func mustB(name string) int {
	i := findB(name)
	if i < 0 {
		panic("lattice: no such book: " + name)
	}
	return i
}

// Open creates a clearing book. One name, one book.
func Open(cur realm, name string) {
	if name == "" {
		panic("lattice: empty book name")
	}
	if findB(name) >= 0 {
		panic("lattice: that book already exists")
	}
	books = append(books, Book{Name: name, Next: 1})
}

// Record adds an obligation. Zero and negative amounts are refused: a
// zero-amount row is invisible to any sum but occupies an id.
func Record(cur realm, name string, from string, to string, amount int64) int64 {
	b := mustB(name)
	if from == "" || to == "" {
		panic("lattice: empty party")
	}
	if from == to {
		panic("lattice: a party cannot owe itself")
	}
	if amount <= 0 {
		panic("lattice: amount must be positive")
	}
	if len(books[b].Rows) >= 1024 {
		panic("lattice: book is full")
	}
	id := books[b].Next
	books[b].Next++
	books[b].Rows = append(books[b].Rows, Obligation{ID: id, From: from, To: to, Amount: amount})
	return id
}

// MarkPaid flips one obligation to paid. The row stays: the gross is the audit
// trail, and a book whose rows disappear cannot show that it was discharged.
func MarkPaid(cur realm, name string, id int64) {
	b := mustB(name)
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].ID != id {
			continue
		}
		if books[b].Rows[i].Paid {
			panic("lattice: obligation already settled")
		}
		books[b].Rows[i].Paid = true
		return
	}
	panic("lattice: no such obligation: " + strconv.FormatInt(id, 10))
}

// ---- netting ---------------------------------------------------------------

// parties returns every party in first-appearance order. A map would do, but a
// deterministic order is what makes LastTransferSet reproducible.
func parties(b int) []string {
	out := []string{}
	for i := 0; i < len(books[b].Rows); i++ {
		r := books[b].Rows[i]
		if r.Paid {
			continue
		}
		if !hasStr(out, r.From) {
			out = append(out, r.From)
		}
		if !hasStr(out, r.To) {
			out = append(out, r.To)
		}
	}
	return out
}

func hasStr(l []string, s string) bool {
	for i := 0; i < len(l); i++ {
		if l[i] == s {
			return true
		}
	}
	return false
}

// NetOf is the party's net position over UNPAID obligations: positive means the
// party is owed money, negative means it owes. Computed from the rows on every
// call — nothing is cached, so a retried Record cannot double-count.
func NetOf(name string, who string) int64 {
	b := findB(name)
	if b < 0 {
		return 0
	}
	var net int64
	for i := 0; i < len(books[b].Rows); i++ {
		r := books[b].Rows[i]
		if r.Paid {
			continue
		}
		if r.To == who {
			net += r.Amount
		}
		if r.From == who {
			net -= r.Amount
		}
	}
	return net
}

// GrossOf is the sum of all unpaid obligations. Netting's whole claim is that
// the settled amount is smaller than this.
func GrossOf(name string) int64 {
	b := findB(name)
	if b < 0 {
		return 0
	}
	var t int64
	for i := 0; i < len(books[b].Rows); i++ {
		if !books[b].Rows[i].Paid {
			t += books[b].Rows[i].Amount
		}
	}
	return t
}

// Transfer is one settlement leg.
type Transfer struct {
	From   string
	To     string
	Amount int64
}

// Settle computes the settlement legs: repeatedly match the largest net debtor
// with the largest net creditor and move min(debt, credit). Every leg discharges
// both sides, so the leg count is at most parties-1 and the settled total is the
// sum of the positive net positions — not the gross.
func Settle(name string) []Transfer {
	b := findB(name)
	if b < 0 {
		return nil
	}
	ps := parties(b)
	nets := make([]int64, len(ps))
	for i := 0; i < len(ps); i++ {
		nets[i] = NetOf(name, ps[i])
	}
	out := []Transfer{}
	for {
		di, ci := -1, -1
		for i := 0; i < len(ps); i++ {
			if nets[i] < 0 && (di < 0 || nets[i] < nets[di]) {
				di = i
			}
			if nets[i] > 0 && (ci < 0 || nets[i] > nets[ci]) {
				ci = i
			}
		}
		if di < 0 || ci < 0 {
			break
		}
		amt := -nets[di]
		if nets[ci] < amt {
			amt = nets[ci]
		}
		out = append(out, Transfer{From: ps[di], To: ps[ci], Amount: amt})
		nets[di] += amt
		nets[ci] -= amt
	}
	return out
}

// SettledTotal is what the settlement actually moves: the sum of the legs.
func SettledTotal(name string) int64 {
	var t int64
	for _, x := range Settle(name) {
		t += x.Amount
	}
	return t
}

// ---- reads -----------------------------------------------------------------

func BookCount() int { return len(books) }

func RowCount(name string) int {
	b := findB(name)
	if b < 0 {
		return 0
	}
	return len(books[b].Rows)
}

func PartyCount(name string) int {
	b := findB(name)
	if b < 0 {
		return 0
	}
	return len(parties(b))
}

func IsPaid(name string, id int64) bool {
	b := findB(name)
	if b < 0 {
		return false
	}
	for i := 0; i < len(books[b].Rows); i++ {
		if books[b].Rows[i].ID == id {
			return books[b].Rows[i].Paid
		}
	}
	return false
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Lattice\n\nMultilateral netting: obligations are recorded gross, and settlement moves\nthe net.\n\n"
	if len(books) == 0 {
		return s + "No books yet.\n"
	}
	for i := 0; i < len(books); i++ {
		bk := books[i]
		s += "## " + bk.Name + "\n\n"
		s += "| id | from | to | amount | paid |\n|---|---|---|---|---|\n"
		for j := 0; j < len(bk.Rows); j++ {
			r := bk.Rows[j]
			paid := "no"
			if r.Paid {
				paid = "yes"
			}
			s += "| " + strconv.FormatInt(r.ID, 10) + " | " + r.From + " | " + r.To + " | " +
				strconv.FormatInt(r.Amount, 10) + " | " + paid + " |\n"
		}
		s += "\ngross " + strconv.FormatInt(GrossOf(bk.Name), 10) +
			" · settled " + strconv.FormatInt(SettledTotal(bk.Name), 10) + "\n\n"
		s += "| settlement leg | from | to | amount |\n|---|---|---|---|\n"
		for _, t := range Settle(bk.Name) {
			s += "| | " + t.From + " | " + t.To + " | " + strconv.FormatInt(t.Amount, 10) + " |\n"
		}
		s += "\n"
	}
	return s
}
