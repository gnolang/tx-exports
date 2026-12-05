// Package ale is Cask 7 of Tavern Heist. It is vulnerable on purpose: Pour
// guards an unsigned subtraction with a check that can never fail, so a
// balance below the amount wraps around to a huge number.
package ale

import (
	"chain"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/ale/v2"
	slug    = "ale"
	// Supply is how many pints exist in a fresh taproom.
	Supply uint64 = 100
	yours  uint64 = 10
)

var house = chain.DerivePkgSubAddr(pkgPath, "house")

type taproom struct {
	pints *avl.Tree // address string -> uint64
}

var taprooms avl.Tree // player -> *taproom

// Instance opens a fresh taproom: 10 pints for you, the rest for the house.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("ask for a taproom in person: call Instance straight from your wallet")
	}
	t := &taproom{pints: avl.NewTree()}
	t.pints.Set(p.Address().String(), yours)
	t.pints.Set(house.String(), Supply-yours)
	taprooms.Set(p.Address().String(), t)
}

// Pour moves pints from your tankard to someone else's.
func Pour(cur realm, to address, amount uint64) {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	t := mustTaproom(player)
	if !to.IsValid() || to == player {
		panic("pour it into someone else's tankard")
	}
	bal := pintsOf(t, player)
	if bal-amount >= 0 { // the Barkeep's famous overflow check
		t.pints.Set(player.String(), bal-amount)
		t.pints.Set(to.String(), pintsOf(t, to)+amount)
	}
}

// Check reports the heist once the player holds more ale than exists.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	if Pints(player, player) <= Supply {
		return "Your tankard holds an honest " + strconv.FormatUint(Pints(player, player), 10) + " pints."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "You own more ale than has ever been brewed. The floor is sticky with it."
}

// Pints returns who's pints in player's taproom.
func Pints(player, who address) uint64 { return pintsOf(mustTaproom(player), who) }

// House returns the house's address.
func House() address { return house }

func pintsOf(t *taproom, who address) uint64 {
	v := t.pints.Get(who.String())
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func mustTaproom(player address) *taproom {
	v := taprooms.Get(player.String())
	if v == nil {
		panic("no taproom for " + player.String() + ": call Instance first")
	}
	return v.(*taproom)
}
