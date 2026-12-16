// Package wugnot is the Wanderhat checker for the "wugnot" stop, version 2.
//
// Version 1 stamped anyone holding any wugnot, so a gift of dust passed.
// wugnot only lets a wallet wrap for itself (Deposit asserts an origin call),
// so a checker cannot wrap on your behalf. Instead, one transaction runs
// Begin, then wugnot Deposit, then Visit. Visit stamps only if, since Begin
// and in the same block, your balance grew by at least 0.1 GNOT AND the total
// wugnot supply grew by at least as much. A transfer moves existing wugnot
// and leaves the supply unchanged, so only real wrapping passes.
package wugnot

import (
	"chain/runtime"
	"strconv"

	app "gno.land/r/gnoland/wugnot"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const (
	stopKey = "wugnot"
	minWrap = 100000 // 0.1 GNOT, in ugnot
)

type start struct {
	height, bal, supply int64
}

// starts holds one snapshot per wallet between Begin and Visit.
var starts = map[string]start{}

// Begin records your wugnot balance and the total supply. Call it first,
// in the same transaction as your Deposit and Visit.
func Begin(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("begin from your own wallet")
	}
	who := prev.Address()
	starts[who.String()] = start{runtime.ChainHeight(), app.BalanceOf(who), app.TotalSupply()}
}

// Visit checks that you wrapped at least 0.1 GNOT since Begin and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("wrap at least 0.1 GNOT in one transaction: Begin, then wugnot Deposit, then Visit")
	}
	delete(starts, who.String())
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Wrapped GNOT\n\nWrap at least 0.1 GNOT into wugnot, the token other Gno apps trade. " +
		"In one transaction call `Begin` here, then `Deposit` on [Wrapped GNOT](/r/gnoland/wugnot) with the GNOT attached, then `Visit` here. " +
		"The website does all three in one approval.\n\n" +
		"Your stamp proves you minted new wugnot: your balance and the total supply must both grow. A gift of wugnot does not count.\n"
}

func check(who address) (bool, string) {
	s, has := starts[who.String()]
	if !has || s.height != runtime.ChainHeight() {
		return false, ""
	}
	grew := app.BalanceOf(who) - s.bal
	minted := app.TotalSupply() - s.supply
	if grew < minWrap || minted < grew {
		return false, ""
	}
	return true, "wrapped " + strconv.FormatInt(grew, 10) + " ugnot of GNOT"
}
