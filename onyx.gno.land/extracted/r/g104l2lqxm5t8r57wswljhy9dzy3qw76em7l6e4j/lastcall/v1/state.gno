package lastcall

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var (
	vaultAddr address // this realm's address, captured in init
	webPath   string  // this realm's gnoweb path, e.g. /r/g1.../lastcall/v1

	currentTick    int64
	lastReveal     = anchor
	priceMicro     = s0Micro
	lastTickHeight int64

	totalReserved int64 // ugnot the vault must keep for open and owed payouts
	premiumsIn    int64 // ugnot received from Buy
	paidOut       int64 // ugnot paid by Sell and Claim

	series      = avl.NewTree() // id -> *Series
	byExpiry    = avl.NewTree() // padded expiry tick -> *avl.Tree of series ids
	positions   = avl.NewTree() // "addr/id" -> *Position
	traderIndex = avl.NewTree() // addr -> *avl.Tree of series ids
	stats       = avl.NewTree() // addr -> *TraderStats
	history     = avl.NewTree() // padded tick index -> TickRecord

	abandoned, paused bool
)

func init(cur realm) {
	vaultAddr = cur.Address()
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	lastTickHeight = runtime.ChainHeight()
	listSeries(firstExpiry)
	listSeries(shortExpiry)
	listSeries(longExpiry)
}

// nextTickHeight is the first block at which the bell may ring.
func nextTickHeight() int64 {
	return lastTickHeight + tickBlocks
}

// isHalted reports whether the keeper missed enough bells for Abandon.
func isHalted() bool {
	return runtime.ChainHeight() >= nextTickHeight()+haltAfterTicksMissed*tickBlocks
}

// seriesExpiringAt returns the ids of the series that expire at tick.
func seriesExpiringAt(tick int64) []string {
	var ids []string
	if v := byExpiry.Get(padTick(tick)); v != nil {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			ids = append(ids, id)
			return false
		})
	}
	return ids
}

func positionKey(owner address, id string) string {
	return owner.String() + "/" + id
}

func getSeries(id string) *Series {
	v := series.Get(id)
	if v == nil {
		return nil
	}
	return v.(*Series)
}

func getPosition(owner address, id string) *Position {
	v := positions.Get(positionKey(owner, id))
	if v == nil {
		return nil
	}
	return v.(*Position)
}

func getStats(owner address) *TraderStats {
	v := stats.Get(owner.String())
	if v == nil {
		s := &TraderStats{}
		stats.Set(owner.String(), s)
		return s
	}
	return v.(*TraderStats)
}

func indexPosition(owner address, id string) {
	var ids *avl.Tree
	if v := traderIndex.Get(owner.String()); v != nil {
		ids = v.(*avl.Tree)
	} else {
		ids = avl.NewTree()
		traderIndex.Set(owner.String(), ids)
	}
	ids.Set(id, true)
}

func removePosition(owner address, id string) {
	positions.Remove(positionKey(owner, id))
	if v := traderIndex.Get(owner.String()); v != nil {
		v.(*avl.Tree).Remove(id)
	}
}
