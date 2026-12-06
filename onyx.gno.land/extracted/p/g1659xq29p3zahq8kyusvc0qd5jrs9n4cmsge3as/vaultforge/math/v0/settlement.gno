package math

// These are caller-owned values, never realm-owned financial records or
// capabilities. The core must build them from its own frozen private state.
type Snapshot struct {
	Backing, Supply, PendingDeposits, FundedClaims, LockedShares, Budget int64
}

type Deposit struct {
	ID, Assets, MinShares int64
}

type Redemption struct {
	ID, PendingShares, OriginalShares, MinAssets int64
}

type DepositResult struct {
	ID, AdmittedAssets, MintedShares, RefundAssets int64
}

type RedemptionResult struct {
	ID, BurnedShares, ReservedAssets, RemainingShares int64
}

type Plan struct {
	BackingAfter, SupplyAfter, PendingAfter, ClaimsAfter       int64
	AdmittedAssets, MintedShares, BurnedShares, ReservedAssets int64
	Deposits                                                   []DepositResult
	Redemptions                                                []RedemptionResult
}

// MaxPlanRecords is a computational bound, not a measured node settlement cap.
const MaxPlanRecords = 64

// BuildPlan prices both directions from one pre-flow ratio. It has no token,
// realm, callback, policy mutation or custody authority. Invalid numeric or
// identity state aborts planning; it never resolves overflow by request order.
func BuildPlan(s Snapshot, deposits []Deposit, redemptions []Redemption) Plan {
	if s.Backing <= 0 || s.Supply <= 0 || s.LockedShares <= 0 || s.LockedShares > s.Supply {
		panic("vaultmath: invalid or insolvent snapshot")
	}
	nonnegative(s.PendingDeposits)
	nonnegative(s.FundedClaims)
	nonnegative(s.Budget)
	if s.Budget > s.Backing || len(deposits)+len(redemptions) > MaxPlanRecords {
		panic("vaultmath: invalid budget or batch capacity")
	}
	// Canonical asset supply bounds total controlled settlement-asset units.
	Add(Add(s.Backing, s.PendingDeposits), s.FundedClaims)
	ids := make(map[int64]bool)
	var depositTotal, requestedShares int64
	for _, d := range deposits {
		if d.ID <= 0 || ids[d.ID] || d.Assets <= 0 || d.MinShares < 0 {
			panic("vaultmath: invalid deposit")
		}
		ids[d.ID] = true
		depositTotal = Add(depositTotal, d.Assets)
	}
	for _, r := range redemptions {
		if r.ID <= 0 || ids[r.ID] || r.PendingShares <= 0 || r.OriginalShares < r.PendingShares || r.MinAssets < 0 {
			panic("vaultmath: invalid redemption")
		}
		ids[r.ID] = true
		requestedShares = Add(requestedShares, r.PendingShares)
	}
	if depositTotal > s.PendingDeposits || requestedShares > Sub(s.Supply, s.LockedShares) {
		panic("vaultmath: requests exceed owned buckets")
	}
	plan := Plan{Deposits: make([]DepositResult, 0, len(deposits)), Redemptions: make([]RedemptionResult, 0, len(redemptions))}
	targetShares := MulDivFloor(s.Budget, s.Supply, s.Backing)
	if targetShares > requestedShares {
		targetShares = requestedShares
	}
	for _, r := range redemptions {
		// The loop is empty when requestedShares=0, so no zero division occurs.
		filled := MulDivFloor(r.PendingShares, targetShares, requestedShares)
		assets := MulDivFloor(filled, s.Backing, s.Supply)
		if filled == 0 || assets == 0 || !ProductGTE(assets, r.OriginalShares, r.MinAssets, filled) {
			filled, assets = 0, 0
		}
		plan.Redemptions = append(plan.Redemptions, RedemptionResult{r.ID, filled, assets, Sub(r.PendingShares, filled)})
		plan.BurnedShares = Add(plan.BurnedShares, filled)
		plan.ReservedAssets = Add(plan.ReservedAssets, assets)
	}
	for _, d := range deposits {
		minted := MulDivFloor(d.Assets, s.Supply, s.Backing)
		result := DepositResult{ID: d.ID, RefundAssets: d.Assets}
		if minted > 0 && minted >= d.MinShares {
			result.AdmittedAssets, result.MintedShares, result.RefundAssets = d.Assets, minted, 0
			plan.AdmittedAssets = Add(plan.AdmittedAssets, d.Assets)
			plan.MintedShares = Add(plan.MintedShares, minted)
		}
		plan.Deposits = append(plan.Deposits, result)
	}
	plan.BackingAfter = Add(Sub(s.Backing, plan.ReservedAssets), plan.AdmittedAssets)
	plan.SupplyAfter = Add(Sub(s.Supply, plan.BurnedShares), plan.MintedShares)
	plan.PendingAfter = Sub(s.PendingDeposits, plan.AdmittedAssets)
	plan.ClaimsAfter = Add(s.FundedClaims, plan.ReservedAssets)
	if plan.ReservedAssets > s.Budget || plan.SupplyAfter < s.LockedShares ||
		!ProductGTE(plan.BackingAfter, s.Supply, s.Backing, plan.SupplyAfter) {
		panic("vaultmath: invalid settlement post-state")
	}
	return plan
}
