package access

import (
	"chain/runtime/unsafe"

	"gno.land/p/nym-pigeon999/rc0/access/v0"
)

// must panics with err in this realm's format.
// A nil err is a no-op.
func must(err error) {
	if err == nil {
		return
	}

	if accessError, ok := err.(*access.Error); ok {
		fail(accessError.Code, accessError.Detail)
	}

	fail(ErrInvalidArgument, err.Error())
}

// invariant fails when a condition that only a bug can break is false.
func invariant(holds bool, detail string) {
	if !holds {
		fail(ErrInvariant, detail)
	}
}

// assertNoCoins rejects coins attached to a call: this realm takes none and would keep them.
func assertNoCoins(cur realm) {
	if !cur.Previous().IsUserCall() {
		return
	}

	for _, coin := range unsafe.OriginSend() {
		if coin.Amount != 0 {
			fail(ErrInvalidArgument, "this call takes no coins")
		}
	}
}
