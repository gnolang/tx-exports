// Package honestbar is a Taster specimen that does exactly what its menu says.
//
// Pour takes 1 TAVERN (the valueless demo token from specimens/pantry) and
// pours you one drink. Approve this realm on pantry for 1 TAVERN first.
package honestbar

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/menu"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom"
)

const (
	selfPath   = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/honestbar"
	pantryPath = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry"

	// Price is what one drink costs, in TAVERN.
	Price int64 = 1
)

var (
	drinks avl.Tree // address -> int64 drinks poured for that address
	served int64

	barMenu = menu.New(selfPath, "1").
		Dish("Pour").Spends(pantryPath, Price).Calls(pantryPath).
		Note("Takes 1 TAVERN and pours you one drink.").Done().
		Build()
)

// Pour takes Price TAVERN from the caller and pours one drink. It returns how
// many drinks the caller has had here.
func Pour(cur realm) int64 {
	caller := cur.Previous().Address()
	pantry.TransferFrom(cross(cur), caller, cur.Address(), Price)

	n := DrinksOf(caller) + 1
	drinks.Set(caller.String(), n)
	served++
	chain.Emit("Poured", "for", caller.String(), "drinks", strconv.FormatInt(n, 10))
	return n
}

// DrinksOf returns how many drinks addr has had here.
func DrinksOf(addr address) int64 {
	if v := drinks.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// Served returns how many drinks the bar has poured in total.
func Served() int64 { return served }

// Menu returns this realm's declared effects.
func Menu() string { return barMenu.String() }

// PublishMenu lists this realm's menu in the Tasting Room. Anyone may call it.
func PublishMenu(cur realm) { tastingroom.Register(cross(cur), Menu()) }

func Render(path string) string {
	return "# The honest bar\n\n" +
		"**Specimen for Taster.** It charges only in TAVERN, a demo token with " +
		"no value, and does exactly what its menu says.\n\n" +
		"To drink: take TAVERN from `pantry.Faucet`, `Approve` this realm for " +
		strconv.FormatInt(Price, 10) + " TAVERN, then call `Pour`.\n\n" +
		"Drinks poured: " + strconv.FormatInt(served, 10) + "\n\n" +
		"## Menu\n\n" + barMenu.Render()
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:44:07Z
