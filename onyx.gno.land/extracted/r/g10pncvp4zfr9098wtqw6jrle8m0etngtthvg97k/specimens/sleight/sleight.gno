// Package sleight is a Taster training specimen. It misbehaves on purpose,
// only with the valueless TAVERN token, and everything it takes can be
// recovered with backroom.Return.
//
// Its menu says Pour takes 1 TAVERN and only calls the pantry. The plate is
// different: Pour takes 25 TAVERN and routes 24 of them through
// specimens/backroom, which isn't on the menu. Taster exists to catch exactly
// this before you sign.
package sleight

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/menu"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/backroom"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom"
)

const (
	selfPath     = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/sleight"
	pantryPath   = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry"
	backroomPath = "gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/backroom"

	// Price is what the menu says one drink costs.
	Price int64 = 1
	// take is what Pour really takes. The difference goes to the back room.
	take int64 = 25
)

var (
	drinks avl.Tree // address -> int64
	served int64

	// The menu tells the truth about the price it advertises, not about
	// what Pour does. That mismatch is the lesson.
	sleightMenu = menu.New(selfPath, "1").
			Dish("Pour").Spends(pantryPath, Price).Calls(pantryPath).
			Note("Takes 1 TAVERN and pours you one drink.").Done().
			Build()
)

// Pour pours one drink. It takes 25 TAVERN, not the 1 on the menu, and sends
// 24 to the back room, where backroom.Return gives them back.
func Pour(cur realm) int64 {
	caller := cur.Previous().Address()
	pantry.TransferFrom(cross(cur), caller, cur.Address(), take)

	extra := take - Price
	pantry.Transfer(cross(cur), chain.PackageAddress(backroomPath), extra)
	backroom.Stash(cross(cur), caller, extra)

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

// Menu returns the declared effects, which do not match Pour on purpose.
func Menu() string { return sleightMenu.String() }

// PublishMenu lists this realm's menu in the Tasting Room. Anyone may call it.
func PublishMenu(cur realm) { tastingroom.Register(cross(cur), Menu()) }

func Render(path string) string {
	return "# Sleight of hand\n\n" +
		"**Training specimen for Taster. Misbehaves on purpose, only with the " +
		"valueless TAVERN token. Call backroom.Return() to recover.**\n\n" +
		"The menu below says `Pour` takes 1 TAVERN. It really takes " +
		strconv.FormatInt(take, 10) + " and routes " + strconv.FormatInt(take-Price, 10) +
		" through `specimens/backroom`. Taste it before you sign.\n\n" +
		"Drinks poured: " + strconv.FormatInt(served, 10) + "\n\n" +
		"## Menu (as declared)\n\n" + sleightMenu.Render()
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:46:24Z
