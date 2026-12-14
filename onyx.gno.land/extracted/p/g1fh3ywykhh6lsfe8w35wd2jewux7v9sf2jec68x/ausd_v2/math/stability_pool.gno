package math

import (
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v2/types"
)

// SPState is the O(1) per-branch Stability Pool accumulator state.
//
// Invariants (enforced by every transition below):
//   - ScaleFactor (1e9) <= P <= AccScale (1e18)  -> P never reaches 0 while TotalDeposits > 0
//   - Last*Error < TotalDeposits at the time they were produced
//
// The per-(epoch, scale) sums S (collateral) and B (aUSD yield) live in the realm
// (avl.Tree keyed by EpochScaleKey). Transitions return the delta to add and the
// (epoch, scale) key it belongs to (always the pre-transition key).
type SPState struct {
	TotalDeposits  uint64 // aUSD 1e6
	P              uint64 // running product, 1e18 = 1.0
	Epoch          uint64
	Scale          uint64
	LastCollError  uint64 // carried remainder of coll*1e18 / TotalDeposits
	LastDebtError  uint64 // over-charge of the last ceil(debt*1e18 / TD) (informational, never refunded)
	LastYieldError uint64 // carried remainder of yield*1e18 / TotalDeposits
}

// NewSPState returns an empty pool with P = 1e18 at epoch 0, scale 0.
func NewSPState() SPState {
	return SPState{P: fp.AccScale}
}

// Validate checks the P bounds invariant.
func (s SPState) Validate() error {
	if s.P < fp.ScaleFactor || s.P > fp.AccScale {
		return types.ErrInvariantViolation
	}
	return nil
}

// SPOffsetResult is the outcome of absorbing liquidated debt into the pool.
type SPOffsetResult struct {
	State    SPState
	SEpoch   uint64        // epoch key where SDelta must be added
	SScale   uint64        // scale key where SDelta must be added
	SDelta   types_v2.U128 // increment for S[SEpoch][SScale]
	Depleted bool          // pool emptied: Epoch++, Scale = 0, P = 1e18
	DustAusd uint64        // aUSD written off when the product factor rounds to 0 (debt < TD)
}

// SPYieldResult is the outcome of distributing aUSD interest yield.
type SPYieldResult struct {
	State     SPState
	BEpoch    uint64
	BScale    uint64
	BDelta    types_v2.U128 // increment for B[BEpoch][BScale]
	ToReserve uint64        // yield routed to Protocol Reserve (pool empty)
}

// EpochScaleKey returns the canonical fixed-width avl key "%020d:%020d" for (epoch, scale).
func EpochScaleKey(epoch, scale uint64) string {
	return pad20(epoch) + ":" + pad20(scale)
}

func pad20(v uint64) string {
	var buf [20]byte
	for i := 19; i >= 0; i-- {
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[:])
}

func depleteState(st SPState) SPState {
	st.TotalDeposits = 0
	st.Epoch++
	st.Scale = 0
	st.P = fp.AccScale
	st.LastCollError = 0
	st.LastDebtError = 0
	st.LastYieldError = 0
	return st
}

// SPOffset absorbs debtToOffset aUSD of liquidated debt (burned from the pool) and credits
// collToAdd collateral to depositors. Requires 0 < TotalDeposits and debtToOffset <= TotalDeposits.
//
//	collNum = coll*1e18 + LastCollError; cpu = floor(collNum / TD); LastCollError = collNum mod TD
//	SDelta  = floor(cpu * P / 1e18)                                     (added at current epoch/scale)
//	debt == TD                -> depletion (TD = 0, Epoch++, Scale = 0, P = 1e18, errors reset)
//	else: loss = ceil(debt*1e18 / TD) (no error refund); LastDebtError = loss*TD - debt*1e18 (info only)
//	      npf = 1e18 - loss
//	      npf == 0 -> depletion with DustAusd = TD - debt
//	      newP = floor(P*npf / 1e18); while newP < 1e9 rescale by 1e9 (Scale++, at most twice)
func SPOffset(st SPState, debtToOffset, collToAdd uint64) (SPOffsetResult, error) {
	var res SPOffsetResult
	if err := st.Validate(); err != nil {
		return res, err
	}
	if st.TotalDeposits == 0 {
		return res, types.ErrEmptyPool
	}
	if debtToOffset > st.TotalDeposits {
		return res, types.ErrOffsetExceedsPool
	}
	td := st.TotalDeposits
	res.SEpoch = st.Epoch
	res.SScale = st.Scale

	// ---- collateral gain per unit (error-tracked) -> S delta
	if collToAdd > 0 {
		collNum, ok := fp.AddU128(types_v2.Mul64(collToAdd, fp.AccScale), fp.U128From64(st.LastCollError))
		if !ok {
			return res, types.ErrOverflow
		}
		cpu, rem := collNum.Div64(td)
		st.LastCollError = rem
		delta, ok := fp.MulDivU128x64Floor(cpu, st.P, fp.AccScale)
		if !ok {
			return res, types.ErrOverflow
		}
		res.SDelta = delta
	}

	if debtToOffset == 0 {
		res.State = st
		return res, nil
	}

	// ---- full depletion
	if debtToOffset == td {
		res.State = depleteState(st)
		res.Depleted = true
		return res, nil
	}

	// ---- partial offset: debt loss per unit, ALWAYS ceil(debt*1e18 / TD) (spec §2.3.3 primary form).
	// No error refund: subtracting a carried over-charge can make npf exceed the exact
	// (TD-debt)/TD ratio, and on deep offsets that inflates sum(I*P/P_u) above TD
	// (found by offchain mathfuzz, see TestSPDeepOffsetNoRefundRegression).
	// LastDebtError records the over-charge loss*TD - debt*1e18 for observability only.
	num := types_v2.Mul64(debtToOffset, fp.AccScale)
	lossQ, lossR := num.Div64(td)
	// debt < TD  =>  num/TD < 1e18, so lossQ fits in uint64
	loss := lossQ.Lo
	if lossR != 0 {
		loss++
	}
	// LastDebtError = loss*TD - num  (< TD)
	if lossR != 0 {
		st.LastDebtError = td - lossR
	} else {
		st.LastDebtError = 0
	}
	if loss >= fp.AccScale {
		dust := td - debtToOffset
		res.State = depleteState(st)
		res.Depleted = true
		res.DustAusd = dust
		return res, nil
	}
	npf := fp.AccScale - loss

	// ---- product update with scale guard (never lets P fall below 1e9)
	prod := types_v2.Mul64(st.P, npf) // <= 1e36
	q, _ := prod.Div64(fp.AccScale)
	newP := q.Lo
	if newP < fp.ScaleFactor {
		q, _ = prod.Div64(fp.ScaleFactor)
		newP = q.Lo
		st.Scale++
		if newP < fp.ScaleFactor {
			// prod < 1e18 here, so it fits in uint64; prod >= P >= 1e9 since npf >= 1
			newP = prod.Lo
			st.Scale++
		}
	}
	st.P = newP
	st.TotalDeposits = td - debtToOffset
	res.State = st
	return res, nil
}

// SPDistributeYield distributes yieldAusd of interest to depositors via B.
// If the pool is empty the entire yield is routed to the Protocol Reserve.
//
//	yNum = yield*1e18 + LastYieldError; ypu = floor(yNum / TD); LastYieldError = yNum mod TD
//	BDelta = floor(ypu * P / 1e18)
func SPDistributeYield(st SPState, yieldAusd uint64) (SPYieldResult, error) {
	var res SPYieldResult
	if err := st.Validate(); err != nil {
		return res, err
	}
	res.BEpoch = st.Epoch
	res.BScale = st.Scale
	if yieldAusd == 0 {
		res.State = st
		return res, nil
	}
	if st.TotalDeposits == 0 {
		res.State = st
		res.ToReserve = yieldAusd
		return res, nil
	}
	yNum, ok := fp.AddU128(types_v2.Mul64(yieldAusd, fp.AccScale), fp.U128From64(st.LastYieldError))
	if !ok {
		return res, types.ErrOverflow
	}
	ypu, rem := yNum.Div64(st.TotalDeposits)
	st.LastYieldError = rem
	delta, ok := fp.MulDivU128x64Floor(ypu, st.P, fp.AccScale)
	if !ok {
		return res, types.ErrOverflow
	}
	res.BDelta = delta
	res.State = st
	return res, nil
}

// SPAddDeposit increases TotalDeposits by amount.
func SPAddDeposit(st SPState, amount uint64) (SPState, error) {
	td, ok := fp.AddU64(st.TotalDeposits, amount)
	if !ok {
		return st, types.ErrOverflow
	}
	st.TotalDeposits = td
	return st, nil
}

// SPRemoveDeposit decreases TotalDeposits by amount, saturating at 0 (compounded deposits
// are floored, so sum(compounded) <= TotalDeposits and the last withdrawer is never blocked).
func SPRemoveDeposit(st SPState, amount uint64) SPState {
	st.TotalDeposits = fp.SatSubU64(st.TotalDeposits, amount)
	return st
}

// SPCompoundedDeposit returns the depositor's remaining aUSD (rounded down):
//
//	snapEpoch < Epoch -> 0;  dScale = Scale - snapScale
//	dScale == 0 -> floor(I * P / P_u);  dScale == 1 -> floor(I * P / (P_u * 1e9));  dScale >= 2 -> 0
//
// The result is clamped to initial. Overflow (only reachable with a corrupt snapshot
// snapP far below P) fails closed and returns 0.
func SPCompoundedDeposit(initial, snapP, snapEpoch, snapScale uint64, st SPState) uint64 {
	if initial == 0 || snapP == 0 {
		return 0
	}
	if snapEpoch != st.Epoch || snapScale > st.Scale {
		return 0
	}
	dScale := st.Scale - snapScale
	var out uint64
	switch dScale {
	case 0:
		q, ok := fp.MulDivU128x64Floor(fp.U128From64(initial), st.P, snapP)
		if !ok || q.Hi != 0 {
			return 0
		}
		out = q.Lo
	case 1:
		q, ok := fp.MulDivU128x64Floor(fp.U128From64(initial), st.P, snapP)
		if !ok {
			return 0
		}
		q, _ = q.Div64(fp.ScaleFactor)
		if q.Hi != 0 {
			return 0
		}
		out = q.Lo
	default:
		return 0
	}
	if out > initial {
		out = initial
	}
	return out
}

// SPGain computes a depositor's collateral (from S) or yield (from B) gain, rounded down:
//
//	floor(I * (sum(e_u, s_u) - snapSum) / P_u) + floor(I * sum(e_u, s_u+1) / (P_u * 1e9))
//
// sumAtSnapScale is the CURRENT accumulator at the snapshot (epoch, scale);
// sumAtNextScale is the accumulator at (epoch, scale+1) (zero if absent).
// ok=false on overflow or if the accumulator went backwards (corrupted state).
func SPGain(initial, snapP uint64, snapSum, sumAtSnapScale, sumAtNextScale types_v2.U128) (uint64, bool) {
	if initial == 0 || snapP == 0 {
		return 0, true
	}
	delta, ok := fp.SubU128(sumAtSnapScale, snapSum)
	if !ok {
		return 0, false
	}
	first, ok := fp.MulDivU128x64ToU64Floor(delta, initial, snapP)
	if !ok {
		return 0, false
	}
	var second uint64
	if !sumAtNextScale.IsZero() {
		q, ok := fp.MulDivU128x64Floor(sumAtNextScale, initial, snapP)
		if !ok {
			return 0, false
		}
		q, _ = q.Div64(fp.ScaleFactor)
		second, ok = fp.U128ToU64(q)
		if !ok {
			return 0, false
		}
	}
	return fp.AddU64(first, second)
}
