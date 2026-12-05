// Package bard is Cask 4 of Tavern Heist. It is vulnerable on purpose: Encore
// invokes a caller-supplied callback and hands it a live realm token for the
// purse (Quick Check 4; security guide Class 1a, cur-disclosure).
package bard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/bard/v2"
	slug    = "bard"
	// Seed is how much ugnot each fresh purse holds.
	Seed int64 = 100_000
)

// Song is a patron's request. The bard sings the verse and passes the hat.
type Song func(verse string, hat realm)

type stage struct {
	encores int
}

var stages avl.Tree // player -> *stage

// Stock refills the cellar reserve that seeds new purses.
func Stock(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("stock the cellar in person")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), ReserveAddress(), unsafe.OriginSend())
}

// Instance seats the bard on a fresh stage with a purse topped up to Seed.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("book the bard in person: call Instance straight from your wallet")
	}
	player := p.Address()
	stages.Set(player.String(), &stage{})
	if need := Seed - PurseBalance(player); need > 0 {
		if banker.NewReadonlyBanker().GetCoin(ReserveAddress(), "ugnot") < need {
			panic("the cellar is dry: someone has to Stock it first")
		}
		res := cur.Sub("reserve")
		banker.NewBanker(banker.BankerTypeRealmSend, res).SendCoins(res.Address(), PurseAddress(player), chain.NewCoins(chain.NewCoin("ugnot", need)))
	}
}

// Encore plays your song. Generous to a fault, the bard lends your song his
// purse to pass round as the hat.
func Encore(cur realm, song Song) {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	s := mustStage(player)
	purse := cur.Sub(heistkit.InstanceSubpath(player))
	song("and the gnome sang of gold beneath the floor", purse)
	s.encores++
}

// Check reports the heist once the purse is empty.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	mustStage(player)
	if bal := PurseBalance(player); bal > 0 {
		return "The bard's purse still clinks: " + heistkit.Ugnot(bal) + "."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "The bard finishes his ballad and reaches for an empty purse. Encore!"
}

// --- reads ---

func ReserveAddress() address { return chain.DerivePkgSubAddr(pkgPath, "reserve") }

func PurseAddress(player address) address {
	return chain.DerivePkgSubAddr(pkgPath, heistkit.InstanceSubpath(player))
}

func PurseBalance(player address) int64 {
	return banker.NewReadonlyBanker().GetCoin(PurseAddress(player), "ugnot")
}

func Encores(player address) int { return mustStage(player).encores }

func mustStage(player address) *stage {
	v := stages.Get(player.String())
	if v == nil {
		panic("no stage for " + player.String() + ": call Instance first")
	}
	return v.(*stage)
}
