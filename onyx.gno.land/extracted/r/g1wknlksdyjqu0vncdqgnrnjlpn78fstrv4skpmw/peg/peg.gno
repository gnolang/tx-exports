package peg

// Peg — a collateralized unit whose every mint, redeem and deposit is checked
// against one invariant, recomputed from the rows.
//
// Three choices decide whether a collateralized unit means anything:
//
//   * the invariant is checked on every state change, from the live numbers:
//     units*ratio <= collateral*100. A "check at mint only" design lets a redeem
//     round its own way out of the invariant.
//   * redeeming releases collateral by the exact integer division of the same
//     ratio, so the unit's backing does not shrink by a different rule than it
//     grew by. Rounding up on mint and up again on redeem is how a book ends up
//     with more units than backing.
//   * the ratio is fixed when the book is opened. A ratio that can be lowered
//     after deposits is a promise the issuer can break.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"strconv"
)

// Book is one collateralized book. Ratio is the collateral required per 100
// units, so 150 means 150 collateral for every 100 units issued (150 percent
// collateralized) and 100 means exactly fully collateralized.
type Book struct {
	Name       string
	Ratio      int64 // collateral per 100 units
	Collateral int64
	Units      int64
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
		panic("peg: no such book: " + name)
	}
	return i
}

// Open creates a book with a fixed ratio and no collateral.
func Open(cur realm, name string, ratio int64) {
	if name == "" {
		panic("peg: empty name")
	}
	if findB(name) >= 0 {
		panic("peg: that book already exists")
	}
	if ratio < 100 {
		panic("peg: a ratio below 100 is undercollateralized by construction")
	}
	books = append(books, Book{Name: name, Ratio: ratio})
}

// holds is the one invariant: at all times, the book's units are covered.
func holds(b int) bool {
	return books[b].Units*books[b].Ratio <= books[b].Collateral*100
}

// Deposit adds collateral. It can only improve the invariant.
func Deposit(cur realm, name string, amount int64) int64 {
	b := mustB(name)
	if amount <= 0 {
		panic("peg: amount must be positive")
	}
	books[b].Collateral += amount
	if !holds(b) {
		panic("peg: deposit broke the invariant")
	}
	return books[b].Collateral
}

// Mint issues units against the existing collateral. The invariant is the only
// admission rule: there is no per-call cap and no ladder of levels.
func Mint(cur realm, name string, units int64) int64 {
	b := mustB(name)
	if units <= 0 {
		panic("peg: amount must be positive")
	}
	if (books[b].Units+units)*books[b].Ratio > books[b].Collateral*100 {
		panic("peg: not enough collateral for that many units")
	}
	books[b].Units += units
	if !holds(b) {
		panic("peg: mint broke the invariant")
	}
	return books[b].Units
}

// Redeem burns units and releases collateral by the same ratio, rounded down.
// Rounding down is the conservative side: the book keeps the dust, so rounding
// can never be what pushes it out of the invariant.
func Redeem(cur realm, name string, units int64) int64 {
	b := mustB(name)
	if units <= 0 {
		panic("peg: amount must be positive")
	}
	if units > books[b].Units {
		panic("peg: redeeming more units than exist")
	}
	out := (units * books[b].Ratio) / 100
	if out > books[b].Collateral {
		panic("peg: redeeming more collateral than is held")
	}
	books[b].Units -= units
	books[b].Collateral -= out
	if !holds(b) {
		panic("peg: redeem broke the invariant")
	}
	return out
}

// ---- reads -----------------------------------------------------------------

func Count() int { return len(books) }

func UnitsOf(name string) int64 { return books[mustB(name)].Units }

func CollateralOf(name string) int64 { return books[mustB(name)].Collateral }

func RatioOf(name string) int64 { return books[mustB(name)].Ratio }

// Capacity is how many more units this book could mint right now — derived, not
// stored, so it always agrees with the invariant.
func Capacity(name string) int64 {
	b := findB(name)
	if b < 0 {
		return 0
	}
	room := books[b].Collateral*100 - books[b].Units*books[b].Ratio
	if room < 0 {
		return 0
	}
	return room / books[b].Ratio
}

func Holds(name string) bool {
	b := findB(name)
	if b < 0 {
		return false
	}
	return holds(b)
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Peg\n\nA collateralized unit: every mint, redeem and deposit is checked against\nunits*ratio <= collateral*100.\n\n"
	if len(books) == 0 {
		return s + "No books yet.\n"
	}
	s += "| name | ratio | collateral | units | capacity | holds |\n|---|---|---|---|---|---|\n"
	for i := 0; i < len(books); i++ {
		bk := books[i]
		h := "yes"
		if !holds(i) {
			h = "NO"
		}
		s += "| " + bk.Name + " | " + strconv.FormatInt(bk.Ratio, 10) + " | " +
			strconv.FormatInt(bk.Collateral, 10) + " | " + strconv.FormatInt(bk.Units, 10) + " | " +
			strconv.FormatInt(Capacity(bk.Name), 10) + " | " + h + " |\n"
	}
	return s
}
