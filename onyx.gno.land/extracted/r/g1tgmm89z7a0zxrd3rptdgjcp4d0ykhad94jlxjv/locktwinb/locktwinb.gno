// Package locktwinb is a demo twin for Sightglass (a lock counter, like a bridge's GNOT lock). Locking GNOT adds to a recorded total; the check compares that total with the GNOT the realm holds.
// SeedBug exists only to show a check turning red, and only the deployer
// can call it or Repair.
package locktwinb

import (
	"chain/runtime"
	"chain/runtime/unsafe"
)

var (
	locked int64
	owner  address
)

func init(cur realm) {
	owner = cur.Previous().Address()
}

// Locked is the total the realm's books say is locked.
func Locked() int64 { return locked }

// Lock records the GNOT sent with the call as locked.
func Lock(cur realm) {
	runtime.AssertOriginCall()
	n := int64(unsafe.OriginSend().AmountOf("ugnot"))
	if n <= 0 {
		panic("send some ugnot with the call")
	}
	locked += n
}

// SeedBug records n ugnot as locked that never arrived. Demo only.
func SeedBug(cur realm, n int64) {
	onlyOwner(cur)
	locked += n
}

// Repair takes n back off the recorded total.
func Repair(cur realm, n int64) {
	onlyOwner(cur)
	locked -= n
}

func onlyOwner(cur realm) {
	if cur.Previous().Address() != owner {
		panic("locktwinb: only the deployer can do this")
	}
}
