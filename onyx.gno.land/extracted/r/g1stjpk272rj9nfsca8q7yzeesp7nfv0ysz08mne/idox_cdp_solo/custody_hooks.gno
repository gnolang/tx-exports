package idox_cdp_solo

// LPCustodyAdapter abstracts GnoSwap full-range LP NFT custody (r/gnoswap/position + staker).
type LPCustodyAdapter interface {
	LockPosition(cur realm, owner address, pair string, positionID uint64, tickLower, tickUpper int32) error
	HarvestRewards(cur realm, positionID uint64) (int64, error)
	ReleasePosition(cur realm, to address, positionID uint64) error
}

// LPPriceOracle abstracts deterministic on-chain GnoSwap TWAP pricing for a full-range LP position.
type LPPriceOracle interface {
	ValueFullRangeLP(pair string, liquidity int64) (int64, error)
}

var (
	lpCustodyAdapter LPCustodyAdapter
	priceOracle      LPPriceOracle
	adaptersLocked   bool
)

// LockAdapters wires the GnoSwap custody and TWAP oracle adapters permanently (one-time setup).
func LockAdapters(cur realm, lp LPCustodyAdapter, oracle LPPriceOracle) {
	if adaptersLocked {
		panic("adapters are permanently locked")
	}
	if oracle == nil {
		panic("priceOracle cannot be nil")
	}
	lpCustodyAdapter = lp
	priceOracle = oracle
	adaptersLocked = true
}
