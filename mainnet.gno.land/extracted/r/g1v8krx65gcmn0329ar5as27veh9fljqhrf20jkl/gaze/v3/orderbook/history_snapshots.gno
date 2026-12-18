package orderbook

import (
	"chain"
	"strconv"
	"strings"
)

// Only canonical numeric fields and fixed field names are accepted here.
func snapshotObject(fields ...string) string   { return "{" + strings.Join(fields, ",") + "}" }
func snapshotAmount(key, amount string) string { return "\"" + key + "\":\"" + amount + "\"" }

// Emit the current scale plus the specifically changed pre-fold scale. An
// external reader merges those entries into its cycle cache; no full scale
// array or provider list is traversed or emitted.
func bookCycleSnapshotJSON(s *cycleSums, changedScale int) string {
	indices := []string{snapshotObject(snapshotAmount("scale", strconv.Itoa(s.Scale)),
		snapshotAmount("sum", s.sum(s.Scale).String()))}
	if changedScale != s.Scale {
		indices = append(indices, snapshotObject(snapshotAmount("scale", strconv.Itoa(changedScale)),
			snapshotAmount("sum", s.sum(changedScale).String())))
	}
	return snapshotObject(snapshotAmount("scale", strconv.Itoa(s.Scale)), snapshotAmount("product", s.Product.String()),
		snapshotAmount("segmentDepth", s.SegmentDepth.String()), snapshotAmount("segmentEarned", s.SegmentEarned.String()),
		snapshotAmount("earned", s.Earned.String()), "\"indices\":["+strings.Join(indices, ",")+"]")
}

func emitBookCycleSnapshot(poolId string, cycle int, state *cycleSums, changedScale int) {
	// Pure accounting tests may construct unregistered levels. Only stored
	// pools can be the source of authoritative replay events.
	if askPools == nil || (!askPools.Has(poolId) && !bidPools.Has(poolId)) {
		return
	}
	chain.Emit("BookCycleSnapshot", "version", "1", "poolId", poolId,
		"cycle", strconv.Itoa(cycle), "state", bookCycleSnapshotJSON(state, changedScale))
}

func bookLevelSnapshotJSON(a *levelAccount) string {
	return snapshotObject(snapshotAmount("inventory", a.Inventory.String()), snapshotAmount("earned", a.Earned.String()),
		snapshotAmount("claimed", a.Claimed.String()), snapshotAmount("cycle", strconv.Itoa(a.Cycle)),
		snapshotAmount("remainder", strconv.FormatInt(a.Remainder, 10)), snapshotAmount("providers", strconv.Itoa(a.Providers)),
		snapshotAmount("credited", a.Credited.String()), snapshotAmount("reservedInventory", a.ReservedInventory.String()),
		snapshotAmount("reservedPayout", a.ReservedPayout.String()))
}

func bookPositionSnapshotJSON(p *position) string {
	return snapshotObject(snapshotAmount("amount", p.Amount.String()), snapshotAmount("product", p.Product.String()),
		snapshotAmount("sum", p.Sum.String()), snapshotAmount("scale", strconv.Itoa(p.Scale)),
		snapshotAmount("cycle", strconv.Itoa(p.Cycle)), snapshotAmount("taken", p.Taken.String()),
		snapshotAmount("accrued", p.Accrued.String()), snapshotAmount("paid", p.Paid.String()))
}

func emitBookSnapshot(poolId string, isBid bool, caller, recipient address) {
	var a *levelAccount
	var marketId string
	var isYes bool
	var priceBps int64
	owners := askPositions
	if isBid {
		if !bidPools.Has(poolId) {
			return
		}
		p := bidPools.Get(poolId).(*BidPool)
		a, marketId, isYes, priceBps = p.Account, p.MarketId, p.BuyYes, p.PriceBps
		owners = bidPositions
	} else {
		if !askPools.Has(poolId) {
			return
		}
		p := askPools.Get(poolId).(*AskPool)
		a, marketId, isYes, priceBps = p.Account, p.MarketId, p.IsYes, p.PriceBps
	}
	chain.Emit("BookAccountingSnapshot", "version", "1", "poolId", poolId,
		"marketId", marketId, "isYes", boolString(isYes), "isBid", boolString(isBid),
		"priceBps", strconv.FormatInt(priceBps, 10), "level", bookLevelSnapshotJSON(a),
		"live", bookCycleSnapshotJSON(a.Live, a.Live.Scale))
	accounts := []address{caller}
	if recipient != caller {
		accounts = append(accounts, recipient)
	}
	for _, owner := range accounts {
		p := existingPosition(owners, poolId, owner)
		if p == nil {
			continue
		}
		chain.Emit("BookPositionSnapshot", "version", "1", "poolId", poolId,
			"marketId", marketId, "isYes", boolString(isYes), "isBid", boolString(isBid),
			"owner", owner.String(), "state", bookPositionSnapshotJSON(p))
	}
}
