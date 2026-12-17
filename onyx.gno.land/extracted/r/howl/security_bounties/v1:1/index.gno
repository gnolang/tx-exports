package security_bounties

import (
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Status indexes let a page read just its records. Totals can exceed a
// bank balance: at most maxInt64 bounties times maxInt64 per denomination.
type bountyIndex struct {
	records bptree.BPTree
	totals  bptree.BPTree
}

func (idx *bountyIndex) add(rec *bountyRecord) {
	idx.records.Set(idKey(rec.id), rec)
	for _, coin := range rec.amount {
		total, ok := idx.totals.Get(coin.Denom).(*uint256.Uint)
		if !ok {
			total = uint256.Zero()
			idx.totals.Set(coin.Denom, total)
		}
		total.Add(total, uint256.NewUint(uint64(coin.Amount)))
	}
}

func (idx *bountyIndex) remove(rec *bountyRecord) {
	idx.records.Remove(idKey(rec.id))
	for _, coin := range rec.amount {
		total := idx.totals.Get(coin.Denom).(*uint256.Uint)
		total.Sub(total, uint256.NewUint(uint64(coin.Amount)))
		if total.IsZero() {
			idx.totals.Remove(coin.Denom)
		}
	}
}

func (idx *bountyIndex) summary() string {
	if idx.totals.Size() == 0 {
		return "none"
	}
	parts := make([]string, 0, idx.totals.Size())
	idx.totals.IterateByOffset(0, idx.totals.Size(), func(denom string, value any) bool {
		parts = append(parts, value.(*uint256.Uint).Dec()+denom)
		return false
	})
	return strings.Join(parts, ", ")
}
