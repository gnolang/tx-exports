package clearnet

import (
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
)

var (
	circles      *avl.Tree // circleID -> *Circle
	obligations  *avl.Tree // padUint64(id) -> *Obligation
	receipts     *avl.Tree // padUint64(id) -> *ClearingReceipt
	accountIOUs  *avl.Tree // addr.String() -> []uint64
	accountSaved *avl.Tree // addr.String() -> int64

	nextIOUID     uint64
	nextReceiptID uint64

	totalLiquiditySaved int64
	totalCyclesCleared  int64
	totalSettledGNOT    int64
	totalForgiven       int64
)

func init() {
	initState()
}

func initState() {
	circles = avl.NewTree()
	obligations = avl.NewTree()
	receipts = avl.NewTree()
	accountIOUs = avl.NewTree()
	accountSaved = avl.NewTree()

	nextIOUID = 0
	nextReceiptID = 0
	totalLiquiditySaved = 0
	totalCyclesCleared = 0
	totalSettledGNOT = 0
	totalForgiven = 0

	circles.Set(DefaultCircleID, &Circle{
		ID:            DefaultCircleID,
		Name:          "Gnome Tavern Mutual Credit Circle",
		Description:   "Open multilateral clearing circle for builders, guilds, and contributors on Gno.land.",
		Creator:       address(""),
		CreatedHeight: runtime.ChainHeight(),
	})
}

func getCircle(circleID string) (*Circle, bool) {
	v := circles.Get(circleID)
	if v == nil {
		return nil, false
	}
	return v.(*Circle), true
}

func mustGetCircle(circleID string) *Circle {
	c, ok := getCircle(circleID)
	if !ok {
		panic("clearnet: circle not found: " + circleID)
	}
	return c
}

func getObligationInternal(id uint64) (*Obligation, bool) {
	v := obligations.Get(padUint64(id))
	if v == nil {
		return nil, false
	}
	return v.(*Obligation), true
}

func mustGetObligation(id uint64) *Obligation {
	o, ok := getObligationInternal(id)
	if !ok {
		panic("clearnet: obligation not found")
	}
	return o
}

func indexAccountIOU(addr address, id uint64) {
	key := addr.String()
	var list []uint64
	if v := accountIOUs.Get(key); v != nil {
		list = v.([]uint64)
	}
	list = append(list, id)
	accountIOUs.Set(key, list)
}

func addAccountSaved(addr address, delta int64) {
	if delta <= 0 {
		return
	}
	key := addr.String()
	var cur int64
	if v := accountSaved.Get(key); v != nil {
		cur = v.(int64)
	}
	accountSaved.Set(key, cur+delta)
}

func getAccountSaved(addr address) int64 {
	if v := accountSaved.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}
