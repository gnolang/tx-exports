// Package tipjar is Cask 1 of Tavern Heist. It is vulnerable on purpose: Tip
// credits the coins the transaction carried (OriginSend) without checking that
// the caller is the user who sent them (Quick Check 2).
package tipjar

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

const (
	pkgPath = "gno.land/r/nym-tavernheist001/cellar/tipjar/v2"
	slug    = "tipjar"
	// Seed is how much ugnot each fresh jar holds.
	Seed int64 = 100_000
)

type jar struct {
	credit int64 // ugnot the player may withdraw
}

var jars avl.Tree // player -> *jar

// Stock refills the cellar reserve that seeds new jars. Anyone may stock it.
func Stock(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("stock the cellar in person")
	}
	sent := unsafe.OriginSend()
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), ReserveAddress(), sent)
}

// Instance gives the caller a jar topped up to Seed and a zero credit.
func Instance(cur realm) {
	p := cur.Previous()
	if !p.IsUserCall() {
		panic("ask for a jar in person: call Instance straight from your wallet")
	}
	player := p.Address()
	jars.Set(player.String(), &jar{})
	if need := Seed - JarBalance(player); need > 0 {
		if reserve := banker.NewReadonlyBanker().GetCoin(ReserveAddress(), "ugnot"); reserve < need {
			panic("the cellar is dry: someone has to Stock it first")
		}
		res := cur.Sub("reserve")
		banker.NewBanker(banker.BankerTypeRealmSend, res).SendCoins(res.Address(), JarAddress(player), ugnot(need))
	}
}

// Tip drops coins in your jar and credits you for them.
func Tip(cur realm) {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	j := mustJar(player)
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("a tip with no coins is just a wink")
	}
	// Move what actually arrived in this realm into the jar...
	if have := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot"); have > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), JarAddress(player), ugnot(min64(have, sent)))
	}
	// ...but credit what the transaction says was sent.
	j.credit += sent
}

// Withdraw pays your credit out of your jar to whoever calls.
func Withdraw(cur realm) {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	j := mustJar(player)
	amt := min64(j.credit, JarBalance(player))
	if amt <= 0 {
		panic("you have no credit at this jar")
	}
	j.credit -= amt
	sub := cur.Sub(heistkit.InstanceSubpath(player))
	banker.NewBanker(banker.BankerTypeRealmSend, sub).SendCoins(sub.Address(), p.Address(), ugnot(amt))
}

// Check reports the heist once the player's jar is empty.
func Check(cur realm) string {
	p := cur.Previous()
	player := heistkit.MustPlayer(p.PkgPath(), p.Address())
	mustJar(player)
	if JarBalance(player) > 0 {
		return "The jar still rattles: " + heistkit.Ugnot(JarBalance(player)) + " inside."
	}
	hub.ReportSolved(cross(cur), player.String())
	return "Empty jar, full pockets. The Barkeep starts counting the spoons."
}

// --- reads ---

func ReserveAddress() address { return chain.DerivePkgSubAddr(pkgPath, "reserve") }

func JarAddress(player address) address {
	return chain.DerivePkgSubAddr(pkgPath, heistkit.InstanceSubpath(player))
}

func JarBalance(player address) int64 {
	return banker.NewReadonlyBanker().GetCoin(JarAddress(player), "ugnot")
}

func Credit(player address) int64 { return mustJar(player).credit }

func mustJar(player address) *jar {
	v := jars.Get(player.String())
	if v == nil {
		panic("no jar for " + player.String() + ": call Instance first")
	}
	return v.(*jar)
}

func ugnot(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin("ugnot", n)) }

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}
