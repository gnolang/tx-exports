package pmrouter

import (
	"chain/runtime/unsafe"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/shares"
)

// RoutingOrders returns the opposite book in exact price/FIFO order. The
// limit counts listings, even expired ones, but only live orders are returned.
// A true second result means that listings remain beyond the last one visited.
// The last two results are the posted price (shares, collateral) of that last
// visited listing, live or expired: an unseen listing is priced no better, so a
// caller can prove that it cannot precede a head from another venue. Both are
// zero when nothing was visited.
func RoutingOrders(marketId string, isYes, isBuy bool, limit int) ([]string, bool, *uint256.Uint, *uint256.Uint) {
	if limit <= 0 || limit > MaxRouteScan {
		errors.Fail(errors.Validation, "invalid routing scan limit")
	}
	hashes := []string{}
	b := bookOf(marketId, isYes, !isBuy)
	if b == nil {
		return hashes, false, zero(), zero()
	}
	now := nowUnix()
	visited := 0
	var last *Order
	b.Iterate("", "", func(key string, value any) bool {
		visited++
		last = value.(*Order)
		if now <= last.Deadline {
			hashes = append(hashes, last.Hash)
		}
		return visited == limit
	})
	if last == nil {
		return hashes, false, zero(), zero()
	}
	return hashes, b.Size() > visited, last.Shares.Clone(), last.Collateral.Clone()
}

// QuoteRoutingOrder returns the original price ratio (shares, collateral)
// and an executable fill (shares, collateral). An unfillable order has zero
// fill amounts. The budget is collateral for asks and shares for bids.
func QuoteRoutingOrder(hash string, left *uint256.Uint) (*uint256.Uint, *uint256.Uint, *uint256.Uint, *uint256.Uint) {
	o := getOrder(hash)
	q, payment := zero(), zero()
	if o.Active && nowUnix() <= o.Deadline && !left.IsZero() {
		q = fillableShares(o, left, !o.IsBuy)
		if !q.IsZero() {
			q, payment = fillAmounts(o, q)
		}
	}
	return o.Shares.Clone(), o.Collateral.Clone(), q, payment
}

// FillRoutingOrder settles one planned leg. Only the canonical router can
// prepay an ask by bank transfer. For a bid, fillOrder pulls shares from
// that same authenticated realm, never from a supplied taker address.
func FillRoutingOrder(cur realm, hash string, q, payment *uint256.Uint, to address) (*uint256.Uint, *uint256.Uint) {
	if unsafe.PreviousRealm().PkgPath() != shares.RouterPath {
		errors.Fail(errors.Unauthorized, "caller is not the router")
	}
	errors.RequireAddress("to", to)
	o := getOrder(hash)
	if q.IsZero() || q.Gt(math.Sub(o.Shares, o.SharesFilled)) {
		errors.Fail(errors.Validation, "invalid routing quantity")
	}
	_, expected := fillAmounts(o, q)
	if !payment.Eq(expected) {
		errors.Fail(errors.State, "routing payment changed")
	}
	moved, paid, _ := fillOrder(cur, o, q, to, false)
	return moved, paid
}
