package lastcall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

const maxBatch = 25

// FillOrders runs FillOrder on each actionable order among ids (';'-joined, at
// most maxBatch). Permissionless. Returns how many it acted on.
func FillOrders(cur realm, ids string) int {
	n := 0
	now := time.Now().Unix()
	for _, id := range batchIDs(ids) {
		v := orders.Get(idKey(id))
		if v == nil || !orderActionable(v.(*order), now) {
			continue
		}
		fillOrder(id)
		n++
	}
	return n
}

// FillCloses runs FillClose on each actionable close request among ids
// (';'-joined, at most maxBatch). Permissionless. Returns how many it acted on.
func FillCloses(cur realm, ids string) int {
	n := 0
	now := time.Now().Unix()
	for _, id := range batchIDs(ids) {
		v := perps.Get(idKey(id))
		if v == nil || !closeActionable(v.(*perp), now) {
			continue
		}
		fillClose(id)
		n++
	}
	return n
}

func batchIDs(ids string) []uint64 {
	out := []uint64{}
	if strings.TrimSpace(ids) == "" {
		return out
	}
	parts := strings.Split(ids, ";")
	if len(parts) > maxBatch {
		panic(ufmt.Sprintf("desk: at most %d ids per batch", maxBatch))
	}
	for _, s := range parts {
		id, err := strconv.ParseUint(strings.TrimSpace(s), 10, 64)
		if err != nil {
			panic("desk: bad id " + s)
		}
		out = append(out, id)
	}
	return out
}
