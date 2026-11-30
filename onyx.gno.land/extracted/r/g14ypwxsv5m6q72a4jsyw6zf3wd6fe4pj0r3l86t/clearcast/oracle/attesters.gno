package oracle

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
)

var (
	admin     address
	attesters avl.Tree // key: address string -> true
)

func init() {
	// No AssertOriginCall guard: init() runs during package registration
	// (MsgAddPackage), and AssertOriginCall's check only matches a MsgCall
	// frame (confirmed in gnovm/stdlibs/chain/runtime/native.go) — pairing
	// them here would panic on every real deploy. OriginCaller alone still
	// correctly captures the deployer: there's no exported path that lets
	// anyone else trigger init() again.
	admin = unsafe.OriginCaller()
}

// RegisterAttester admin-gates who may Submit in v1. The natural v2 step
// is to replace this with staking: anyone registers by bonding GNOT, and a
// submission that fails WithinDeviation slashes the bond instead of an
// admin deciding who gets to speak.
func RegisterAttester(cur realm, addr address) {
	assertIsAdmin(cur)
	attesters.Set(addr.String(), true)
}

func RemoveAttester(cur realm, addr address) {
	assertIsAdmin(cur)
	attesters.Remove(addr.String())
}

func isAttester(addr address) bool {
	return attesters.Has(addr.String())
}

// ListAttesters is a free, public read: who is authorized to submit is not
// sensitive (every submission is public on-chain anyway), and publishing
// it costs nothing while letting anyone — a UI, an indexer, another realm
// deciding whether to trust this oracle's current aggregate — see the set
// without needing admin access.
func ListAttesters() []address {
	var out []address
	attesters.Iterate("", "", func(k string, _ interface{}) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// assertIsAdmin uses cur.Previous() rather than OriginCaller, so a
// malicious intermediate realm cannot act as the admin the way it could
// with tx-origin-style auth.
func assertIsAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("clearcast/oracle: spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("clearcast/oracle: admin only")
	}
}
