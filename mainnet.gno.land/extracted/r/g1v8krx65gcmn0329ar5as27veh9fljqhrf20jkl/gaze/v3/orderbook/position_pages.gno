package orderbook

import "gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

const MaxPositionPageSize = 100

// UserPositionsPage is a bounded traversal of one owner's position index.
// A cursor identifies the last visited index entry, not an ordinal offset,
// so clients need not materialize all earlier positions on each page. Reads
// should use one block height when multiple pages form a financial snapshot.
type UserPositionsPage struct {
	Positions  []UserAskView
	NextCursor string
	HasMore    bool
}

func requirePositionCursor(after string) {
	if after == "" {
		return
	}
	if len(after) != 65 || (after[0] != 'A' && after[0] != 'B') {
		errors.Fail(errors.Validation, "invalid position cursor")
	}
	for i := 1; i < len(after); i++ {
		c := after[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			errors.Fail(errors.Validation, "invalid position cursor")
		}
	}
}

// PositionsPageOf returns up to count index entries after an opaque cursor.
// It visits at most count+1 entries, including stale entries, rather than
// scanning an unbounded history to fill a page. Depleted positions remain
// visible while they hold payouts or units from an earlier level cycle.
func PositionsPageOf(user address, after string, count int) UserPositionsPage {
	errors.RequireAddress("user", user)
	if count < 1 || count > MaxPositionPageSize {
		errors.Fail(errors.Validation, "position count must be between 1 and 100")
	}
	requirePositionCursor(after)
	page := UserPositionsPage{Positions: []UserAskView{}}
	if userBook == nil {
		return page
	}
	prefix := user.String() + "/"
	visited := 0
	userBook.Iterate(prefix+after, prefix+"\xff", func(key string, _ any) bool {
		rest := key[len(prefix):]
		if rest <= after {
			return false
		}
		if visited == count {
			page.HasMore = true
			return true
		}
		visited++
		page.NextCursor = rest
		if len(rest) < 2 {
			return false
		}
		poolId := rest[1:]
		if rest[0] == 'A' {
			value := askPools.Get(poolId)
			if value == nil {
				return false
			}
			p := value.(*AskPool)
			units, remaining, pending, _ := AskPositionOf(p.MarketId, p.IsYes, p.PriceBps, user)
			page.Positions = append(page.Positions, UserAskView{MarketId: p.MarketId, IsYes: p.IsYes,
				IsBid: false, PriceBps: p.PriceBps, PoolId: poolId, Scaled: units,
				Withdrawable: remaining, Pending: pending})
		} else if rest[0] == 'B' {
			value := bidPools.Get(poolId)
			if value == nil {
				return false
			}
			p := value.(*BidPool)
			units, remaining, pending, _ := BidPositionOf(p.MarketId, p.BuyYes, p.PriceBps, user)
			page.Positions = append(page.Positions, UserAskView{MarketId: p.MarketId, IsYes: p.BuyYes,
				IsBid: true, PriceBps: p.PriceBps, PoolId: poolId, Scaled: units,
				Withdrawable: remaining, Pending: pending})
		}
		return false
	})
	if !page.HasMore {
		page.NextCursor = ""
	}
	return page
}
