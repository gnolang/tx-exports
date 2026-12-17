package snowball

import (
	"chain/runtime"

	sb "gno.land/p/g1pw2490das7ve8khtfeewmmn0fgrhlkwusg9880/snowball/v1"
	staker "gno.land/r/gnoswap/gov/staker"
)

// VaultAddress is the address users approve before Deposit.
func VaultAddress() address { return vault }

// TotalAssets is the GNS that belongs to shareholders.
func TotalAssets() int64 { return totalAssets() }

// TotalShares is the share supply.
func TotalShares() int64 { return totalShares }

// SharesOf is addr's share balance.
func SharesOf(addr address) int64 { return sharesOf(addr) }

// ValueOf is what addr's shares are worth in GNS now.
func ValueOf(addr address) int64 {
	return sb.AssetsFor(sharesOf(addr), totalShares, totalAssets())
}

// PricePerShare is GNS per share, scaled by 1e6.
func PricePerShare() int64 {
	return sb.AssetsFor(sb.Unit, totalShares, totalAssets())
}

// Pending reports the vault's GNS reward waiting to be harvested.
func Pending() int64 {
	emission, _, err := staker.GetClaimableRewardByAddress(vault)
	if err != nil {
		return 0
	}
	return emission
}

// Stats returns the vault's accounting in one call.
func Stats() (assets, supply, stakedGns, unbondingGns, idleGns, owed int64, holders int) {
	return totalAssets(), totalShares, staked, unbonding, idle(), queue.Total(), depositors
}

// Withdrawals returns addr's queued withdrawals as parallel slices.
func Withdrawals(addr address) (ids, assets, readyAt []int64) {
	for _, r := range queue.Of(addr) {
		ids = append(ids, r.ID)
		assets = append(assets, r.Assets)
		readyAt = append(readyAt, r.ReadyAt)
	}
	return
}

// Harvests returns the recorded harvests, oldest first.
func Harvests() []HarvestRecord { return append([]HarvestRecord{}, harvests...) }

func heightNow() int64 { return runtime.ChainHeight() }
