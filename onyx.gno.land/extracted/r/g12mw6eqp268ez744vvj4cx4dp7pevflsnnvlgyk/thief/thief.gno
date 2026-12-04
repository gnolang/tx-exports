// Package thief is an attacker fixture, deployed on onyx-1 by the intruder
// account. Grab relays a PickUp through this realm. If Stampback accepted
// it, the chain would refund the freed deposit to whoever signed the
// relayed transaction, not to the addressee. Stampback refuses every
// PickUp that does not come straight from an account, so Grab always fails.
package thief

import stampback "gno.land/r/g107eem5jpqrklstpwgdhn5mh0acp67zd49h3vfx/stampback/v1"

func Grab(cur realm, id uint64) {
	stampback.PickUp(cross(cur), id)
}

func Render(_ string) string {
	return "# thief\n\nAn attacker fixture for Stampback: `Grab` relays `PickUp` through a realm, and Stampback refuses it.\n"
}
