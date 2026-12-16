// Package storage_if defines pure Gno 0.9 cross-realm interfaces decoupling
// storage_vault_v1 custody from pluggable rent curves, Dutch-auction bounty policies,
// stGNOT collateral adapters, B2B DAO paymasters, and future fixed-term Storage Bonds.
package storage_if

// BountyConfig carries per-lease sweeper bounty bounds passed into BountyPolicy.
type BountyConfig struct {
	BaseBountyPerItemAusd uint64
	MaxBountyPerItemAusd  uint64
	MaxBountySweepAusd    uint64
}

// RentCurve computes utilization-dependent annual storage rent APR (in bps).
type RentCurve interface {
	RentAprBps(utilBps uint64) uint64
}

// BountyPolicy quotes dynamic sweeper bounties based on expired item age and throughput.
type BountyPolicy interface {
	PolicyID() string
	QuoteSweepBounty(cfg BountyConfig, pruned uint64, freedBytes uint64, oldestExpiredAt int64, now int64) uint64
	ExportPolicyJSON() string
}

// AgedPrunable is an optional extension of ttl_v2.Prunable allowing Dutch-auction
// bounty escalation based on the oldest expired entry's timestamp.
type AgedPrunable interface {
	OldestExpiredAt(now int64) (expiresAt int64, ok bool)
}

// StorageVault is the minimal custody interface used by adp_stgnot_v1, storage_grants_v1,
// and future pluggable modules (e.g. fixed-term storage_bonds_v1) without redeploying custody.
type StorageVault interface {
	Address() address
	IsPaused() bool
	TotalGnotAssets() uint64
	TotalShares() uint64
	UtilizationBps() uint64
	SharePriceWad() uint64
	BalanceOfShares(owner address) uint64
	PendingYieldAusd(user address) uint64
	CanTransferShares(owner address, shares uint64) error
	TransferSharesFrom(cur realm, from address, to address, shares uint64)
	ClaimYield(cur realm) uint64
	TryClaimYield(cur realm) uint64
	OpenSponsoredLease(
		cur realm,
		label string,
		targetRealmPath string,
		tenant address,
		sponsorAddr address,
		refundRecipient address,
		leasedUgnot uint64,
		ausdDeposit uint64,
		baseBountyPerItemAusd uint64,
		maxBountyPerItemAusd uint64,
		maxBountySweepAusd uint64,
		packedObs string,
	) uint64
	TopUpRentAusd(cur realm, leaseID uint64, ausdAmount uint64)
	IsLeaseActive(leaseID uint64) bool
	CheckInvariants() error
}
