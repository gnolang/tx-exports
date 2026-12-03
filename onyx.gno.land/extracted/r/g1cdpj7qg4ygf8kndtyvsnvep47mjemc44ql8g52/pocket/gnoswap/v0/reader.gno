package gnoswap

import (
	govstaker "gno.land/r/gnoswap/gov/staker"
	"gno.land/r/gnoswap/position"
	"gno.land/r/gnoswap/staker"
)

// reader is the slice of GnoSwap's read API the adapter uses. Every method
// maps one-to-one to a public GnoSwap getter, each verified live on mainnet
// with vm/qeval. Tests substitute a fake.
type reader interface {
	GovClaimable(addr address) (int64, map[string]int64, error)
	IsStaked(positionID uint64) bool
	DepositOwner(positionID uint64) (address, error)
	PositionOwner(positionID uint64) (address, error)
	PoolKey(positionID uint64) (string, error)
	UnclaimedFee(positionID uint64) (string, string, error)
	EmissionReward(positionID uint64) (int64, error)
	IncentiveIDs(positionID uint64) ([]string, error)
	IncentiveReward(positionID uint64, incentiveID string) (int64, error)
	IncentiveToken(poolPath, incentiveID string) (string, error)
}

// liveReader calls the GnoSwap realms deployed on the chain.
type liveReader struct{}

func (liveReader) GovClaimable(addr address) (int64, map[string]int64, error) {
	return govstaker.GetClaimableRewardByAddress(addr)
}

func (liveReader) IsStaked(id uint64) bool { return staker.IsStaked(id) }

func (liveReader) DepositOwner(id uint64) (address, error) { return staker.GetDepositOwner(id) }

func (liveReader) PositionOwner(id uint64) (address, error) { return position.GetPositionOwner(id) }

func (liveReader) PoolKey(id uint64) (string, error) { return position.GetPositionPoolKey(id) }

func (liveReader) UnclaimedFee(id uint64) (string, string, error) {
	return position.GetUnclaimedFee(id)
}

func (liveReader) EmissionReward(id uint64) (int64, error) {
	return staker.CollectableEmissionReward(id)
}

func (liveReader) IncentiveIDs(id uint64) ([]string, error) {
	return staker.GetDepositExternalIncentiveIdList(id)
}

func (liveReader) IncentiveReward(id uint64, incentiveID string) (int64, error) {
	return staker.CollectableExternalIncentiveReward(id, incentiveID)
}

func (liveReader) IncentiveToken(poolPath, incentiveID string) (string, error) {
	return staker.GetIncentiveRewardToken(poolPath, incentiveID)
}
