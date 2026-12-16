package gimbal

import "errors"

const DeadShares int64 = 1000

var errShares = errors.New("invalid or insufficient shares")

func CalcMintShares(depositVal, totalValBefore U256, supply int64) (int64, int64, error) {
	if supply < 0 || depositVal.IsZero() { return 0, 0, errShares }
	if supply == 0 {
		n, e := depositVal.ToInt64()
		if e != nil { return 0, 0, e }
		if n <= DeadShares { return 0, 0, errShares }
		return n-DeadShares, DeadShares, nil
	}

	q, e := MulDiv(depositVal, U256FromInt64(supply), totalValBefore)
	if e != nil { return 0, 0, e }
	n, e := q.ToInt64()
	if e != nil || n > maxI64-supply { return 0, 0, errOverflow }
	if n == 0 { return 0, 0, errShares }
	return n, 0, nil
}

func proRata(n, part, total int64) int64 {
	q, _ := MulDiv(U256FromInt64(n), U256FromInt64(part), U256FromInt64(total))
	v, _ := q.ToInt64()
	return v
}
func CalcWithdrawAmounts(shares, supply, x, y int64) (int64, int64, error) {
	if shares <= 0 || shares > supply || x < 0 || y < 0 { return 0, 0, errShares }
	return proRata(x, shares, supply), proRata(y, shares, supply), nil
}
