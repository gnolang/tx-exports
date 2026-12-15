package probea

import (
	"strings"

	"gno.land/p/nt/avl/v0"
)

var owned avl.Tree

func init() {
	track(address("g1rpcqgln2ktjzcf68ftmmay747dv2ar2nnq8wx8"), 41)
}

func track(user address, id uint64) {
	key := user.String()
	var ids []uint64
	if v := owned.Get(key); v != nil {
		ids = v.([]uint64)
	}
	owned.Set(key, append(ids, id))
}

func PositionsOf(user address) []uint64 {
	v := owned.Get(user.String())
	if v == nil {
		return nil
	}
	ids := v.([]uint64)
	out := make([]uint64, len(ids))
	copy(out, ids)
	return out
}

func Render(path string) string {
	addr := address(strings.TrimSpace(path))
	if path == "" || !addr.IsValid() {
		return "enter an address"
	}
	return "positions: " + strings.Repeat("x", len(PositionsOf(addr)))
}
