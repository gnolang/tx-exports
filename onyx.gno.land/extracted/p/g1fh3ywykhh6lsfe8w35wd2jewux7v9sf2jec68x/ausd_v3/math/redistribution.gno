package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/types"
)

// RedistState holds a branch's debt-redistribution accumulators (Liquity L_Coll / L_Debt),
// expressed per unit of stake (the vault's recorded principal debt) scaled by 1e18,
// plus the carried rounding remainders so no collateral / debt leaks across redistributions.
type RedistState struct {
	LColl     types_v2.U128 // RedistCollPerDebt
	LDebt     types_v2.U128 // RedistDebtPerDebt
	ErrorColl uint64
	ErrorDebt uint64
}

// Redistribute spreads collToRedistribute and debtToRedistribute over totalStake
// (sum of stakes of the remaining active vaults in the branch):
//
//	num = x*1e18 + err; perUnit = floor(num / totalStake); err = num mod totalStake; L += perUnit
//
// totalStake == 0 -> ErrDivisionByZero (caller must fall back to the Protocol Reserve).
func Redistribute(st RedistState, collToRedistribute, debtToRedistribute, totalStake uint64) (RedistState, error) {
	if totalStake == 0 {
		return st, types.ErrDivisionByZero
	}
	if collToRedistribute > 0 {
		num, ok := fp.AddU128(types_v2.Mul64(collToRedistribute, fp.AccScale), fp.U128From64(st.ErrorColl))
		if !ok {
			return st, types.ErrOverflow
		}
		per, rem := num.Div64(totalStake)
		l, ok := fp.AddU128(st.LColl, per)
		if !ok {
			return st, types.ErrOverflow
		}
		st.LColl = l
		st.ErrorColl = rem
	}
	if debtToRedistribute > 0 {
		num, ok := fp.AddU128(types_v2.Mul64(debtToRedistribute, fp.AccScale), fp.U128From64(st.ErrorDebt))
		if !ok {
			return st, types.ErrOverflow
		}
		per, rem := num.Div64(totalStake)
		l, ok := fp.AddU128(st.LDebt, per)
		if !ok {
			return st, types.ErrOverflow
		}
		st.LDebt = l
		st.ErrorDebt = rem
	}
	return st, nil
}

// PendingRedistColl returns floor(stake * (LColl - snapshot) / 1e18) (collateral credited to the vault).
func PendingRedistColl(stake uint64, lColl, snapshot types_v2.U128) (uint64, bool) {
	d, ok := fp.SubU128(lColl, snapshot)
	if !ok {
		return 0, false
	}
	return fp.MulDivU128x64ToU64Floor(d, stake, fp.AccScale)
}

// PendingRedistDebt returns ceil(stake * (LDebt - snapshot) / 1e18) (debt owed by the vault).
func PendingRedistDebt(stake uint64, lDebt, snapshot types_v2.U128) (uint64, bool) {
	d, ok := fp.SubU128(lDebt, snapshot)
	if !ok {
		return 0, false
	}
	return fp.MulDivU128x64ToU64Ceil(d, stake, fp.AccScale)
}

// PendingRedist returns both pending collateral (floored) and pending debt (ceiled).
func PendingRedist(stake uint64, st RedistState, snapColl, snapDebt types_v2.U128) (pendingColl, pendingDebt uint64, err error) {
	c, ok := PendingRedistColl(stake, st.LColl, snapColl)
	if !ok {
		return 0, 0, types.ErrOverflow
	}
	d, ok := PendingRedistDebt(stake, st.LDebt, snapDebt)
	if !ok {
		return 0, 0, types.ErrOverflow
	}
	return c, d, nil
}
