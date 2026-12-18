package pmrouter

import (
	"chain/runtime"
	"strings"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
)

// A separate prefix keeps market-specific history outside the range of the
// original account-wide GetUserOrderHashes index.
func ownerMarketKey(user address, marketId string) string {
	return "/" + user.String() + "/" + marketId
}

func GetUserMarketOrderCount(user address, marketId string) int {
	return treeInt(userCount, ownerMarketKey(user, marketId))
}

// GetUserOrders returns a bounded page of the maker's orders, newest first.
// History includes closed orders: they can still have unclaimed proceeds.
func GetUserOrders(user address, offset, limit int) []Order {
	return makerPage(user.String(), offset, limit)
}

// GetUserMarketOrders is the same page restricted to one market. It never
// scans orders in unrelated markets, even at large offsets.
func GetUserMarketOrders(user address, marketId string, offset, limit int) []Order {
	return makerPage(ownerMarketKey(user, marketId), offset, limit)
}

func makerPage(key string, offset, limit int) []Order {
	if offset < 0 {
		offset = 0
	}
	limit = viewLimit(limit)
	end := treeInt(userCount, key) - offset
	out := []Order{}
	if end <= 0 {
		return out
	}
	if end < limit {
		limit = end
	}
	hashes := pageOf(userOrders, key+"/", end-limit, limit)
	for i := len(hashes)-1; i >= 0; i-- {
		out = append(out, GetOrder(hashes[i]))
	}
	return out
}

// JSON text fields below are restricted to canonical addresses, validated
// market IDs, order hashes, and decimal amounts. Never echo arbitrary input.
func observation(marketId string) string {
	if marketId != "" {
		marketId = GetMarketOrPanic(marketId).Id
	}
	return `{"schemaVersion":1,"observedHeight":"` + math.FormatI64(runtime.ChainHeight()) +
		`","observedAt":"` + math.FormatI64(nowUnix()) + `","marketId":"` + marketId + `"`
}

func orderJSON(o Order) string {
	return `{"hash":"` + o.Hash + `","owner":"` + o.Owner.String() + `","marketId":"` + o.MarketId +
		`","isYes":` + boolString(o.IsYes) + `,"isBuy":` + boolString(o.IsBuy) +
		`,"shares":"` + o.Shares.String() + `","collateral":"` + o.Collateral.String() +
		`","sharesFilled":"` + o.SharesFilled.String() + `","collateralFilled":"` + o.CollateralFilled.String() +
		`","deadline":"` + math.FormatI64(o.Deadline) + `","partialFill":` + boolString(o.PartialFill) +
		`,"active":` + boolString(o.Active) + `,"expired":` + boolString(nowUnix() > o.Deadline) +
		`,"fillable":` + boolString(IsOrderActive(o.Hash)) +
		`,"escrowShares":"` + o.EscrowShares.String() + `","escrowCollateral":"` + o.EscrowCollateral.String() +
		`","claimableShares":"` + o.ClaimableShares.String() + `","claimableColl":"` + o.ClaimableColl.String() + `"}`
}

// FrontendOrdersJSON includes the exact count even for an empty page.
// An empty market ID selects all markets.
func FrontendOrdersJSON(account address, marketId string, offset, limit int) string {
	errors.RequireAddress("account", account)
	if offset < 0 || limit < 1 || limit > MaxViewOrders {
		errors.Fail(errors.Validation, "invalid orders page")
	}
	key := account.String()
	if marketId != "" {
		key = ownerMarketKey(account, marketId)
	}
	rows := []string{}
	for _, o := range makerPage(key, offset, limit) {
		rows = append(rows, orderJSON(o))
	}
	return observation(marketId) + `,"account":"` + account.String() + `","offset":` + itoa(offset) +
		`,"total":` + itoa(treeInt(userCount, key)) + `,"orders":[` + strings.Join(rows, ",") + `]}`
}

func depthLevels(marketId string, isYes, isBuy bool) (string, bool) {
	levels := levelsOf(marketId, isYes, isBuy, MaxViewOrders)
	rows := []string{}
	for i, level := range levels {
		if i == 5 {
			break
		}
		rows = append(rows, `{"priceBps":"` + math.FormatI64(level.PriceBps) + `","shares":"` + level.Shares.String() +
			`","collateral":"` + level.Collateral.String() + `","count":` + itoa(level.Count) + `}`)
	}
	return `[` + strings.Join(rows, ",") + `]`, len(levels) > len(rows) || GetListedOrderCount(marketId, isYes, isBuy) > MaxViewOrders
}

func depthSide(marketId string, isYes bool) (string, bool) {
	bids, moreBids := depthLevels(marketId, isYes, true)
	asks, moreAsks := depthLevels(marketId, isYes, false)
	return `{"bids":` + bids + `,"asks":` + asks + `}`, moreBids || moreAsks
}

// FrontendDepthJSON displays up to five indicative levels per book, using
// the same escrow units and rounded prices as GetOrderbook. Execution uses
// the exact price ratio, never this display aggregation.
func FrontendDepthJSON(marketId string) string {
	yes, moreYes := depthSide(marketId, true)
	no, moreNo := depthSide(marketId, false)
	return observation(marketId) + `,"registered":` + boolString(IsRegistered(marketId)) +
		`,"truncated":` + boolString(moreYes || moreNo) + `,"yes":` + yes + `,"no":` + no + `}`
}
