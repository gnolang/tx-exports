// Package wraptwina is a demo twin for Sightglass (a wrapped coin, like wugnot). Depositing GNOT mints the same amount of WTG; the check compares WTG supply with the GNOT the realm holds.
// SeedBug exists only to show a check turning red, and only the deployer
// can call it or Repair.
package wraptwina

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
	owner  address
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Wrapped Twin GNOT", "WTG", 6, 0, cur)
	owner = cur.Previous().Address()
}

// Deposit mints WTG for the GNOT sent with the call.
func Deposit(cur realm) {
	runtime.AssertOriginCall()
	n := int64(unsafe.OriginSend().AmountOf("ugnot"))
	if n <= 0 {
		panic("send some ugnot with the call")
	}
	if err := ledger.Mint(cur.Previous().Address(), n); err != nil {
		panic(err)
	}
}

// SeedBug mints n WTG that no GNOT backs. Demo only.
func SeedBug(cur realm, n int64) {
	onlyOwner(cur)
	if err := ledger.Mint(owner, n); err != nil {
		panic(err)
	}
}

// Repair burns the deployer's unbacked WTG.
func Repair(cur realm, n int64) {
	onlyOwner(cur)
	if err := ledger.Burn(owner, n); err != nil {
		panic(err)
	}
}

func onlyOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("wraptwina: only the deployer can do this")
	}
}
