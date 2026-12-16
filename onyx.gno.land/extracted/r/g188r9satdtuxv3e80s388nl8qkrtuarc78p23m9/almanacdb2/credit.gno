package almanacdb2

import (
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// Credit is a dedicated permissionless direct top-up with no amount
// parameter: the amount is the coins actually attached to the call.
// Passing 20000 is not a valid Credit argument; even a zero-send Credit(id)
// creates no credit (it aborts: zero and mixed-denomination sends are
// rejected).
//
// Require chain/runtime.AssertOriginCall() and cur.Previous().IsUserCall()
// for direct MsgCall intake; unsafe.OriginSend() reports the actual
// attached coins. The receiving account is cur.Address().
func Credit(cur realm, id string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("almanac: Credit requires a direct MsgCall from a user")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 ||
		coins[0].Denom != almanactypes_v1.DenomUgnot ||
		coins[0].Amount <= 0 {
		panic("almanac: Credit requires exactly one positive ugnot send")
	}
	s, ok := getSeries(id)
	if !ok {
		panic("almanac: unknown series")
	}
	amount := coins[0].Amount
	s.Paid += amount
	saveSeries(s)
	totalPaid += amount
}
