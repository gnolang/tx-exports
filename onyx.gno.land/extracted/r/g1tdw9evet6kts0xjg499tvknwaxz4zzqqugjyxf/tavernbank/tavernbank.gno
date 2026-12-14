// Package tavernbank is the demo realm for the scribe SDK: a tavern tab.
// Patrons open a tab, order on credit, let a friend pay for them, and settle.
// It exercises every argument type the client generator supports and gives
// clear signing something real to describe.
package tavernbank

import (
	"strconv"
	"strings"
)

var (
	tabs     = map[string]int64{}   // patron address → amount owed, in pennies
	payers   = map[string]string{}  // patron → friend allowed to settle their tab
	keeper   address                // set at deploy time
	menuOpen = true
)

func init(cur realm) {
	keeper = cur.Previous().Address()
}

// Order adds an item to the caller's tab.
func Order(cur realm, item string, pennies int64) {
	assertOpen()
	if pennies <= 0 {
		panic("price must be positive")
	}
	_ = item
	tabs[cur.Previous().Address().String()] += pennies
}

// AllowPayer lets a friend settle the caller's tab.
func AllowPayer(cur realm, friend address) {
	payers[cur.Previous().Address().String()] = friend.String()
}

// SettleFor clears a patron's tab. Only the patron or their allowed friend may call it.
func SettleFor(cur realm, patron address) {
	caller := cur.Previous().Address().String()
	if caller != patron.String() && payers[patron.String()] != caller {
		panic("not allowed to settle this tab")
	}
	delete(tabs, patron.String())
}

// SetMenuOpen opens or closes the tavern. Keeper only.
func SetMenuOpen(cur realm, open bool) {
	if cur.Previous().Address() != keeper {
		panic("keeper only")
	}
	menuOpen = open
}

// TabOf returns what a patron owes, in pennies.
func TabOf(patron address) int64 {
	return tabs[patron.String()]
}

// Render shows open tabs on gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern tabs\n\n")
	if !menuOpen {
		b.WriteString("_The tavern is closed._\n\n")
	}
	for patron, owed := range tabs {
		b.WriteString("- " + patron + ": " + strconv.FormatInt(owed, 10) + " pennies\n")
	}
	return b.String()
}

func assertOpen() {
	if !menuOpen {
		panic("tavern is closed")
	}
}
