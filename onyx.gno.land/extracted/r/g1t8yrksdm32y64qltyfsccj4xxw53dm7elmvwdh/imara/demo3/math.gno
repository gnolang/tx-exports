package demo3

import "gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/mathx/v1"

const maxAmount uint64 = 1<<63 - 1

func mulDiv(a, b, d uint64) uint64 {
	v, ok := mathx.MulDiv(a, b, d)
	if !ok {
		panic(ErrMath)
	}
	return v
}

func mulDivUp(a, b, d uint64) uint64 {
	v, ok := mathx.MulDivUp(a, b, d)
	if !ok {
		panic(ErrMath)
	}
	return v
}

func addUint(a, b uint64) uint64 {
	v, ok := mathx.AddChecked(a, b)
	if !ok {
		panic(ErrMath)
	}
	return v
}

func add(a, b uint64) uint64 {
	v := addUint(a, b)
	if v > maxAmount {
		panic(ErrMath)
	}
	return v
}

func positive(amount uint64) {
	if amount == 0 {
		panic(ErrAmountZero)
	}
	if amount > maxAmount {
		panic(ErrMath)
	}
}

func icr(coll, debt, price uint64) uint64 {
	v, ok := mathx.ICRBps(coll, debt, price)
	if !ok {
		panic(ErrMath)
	}
	return v
}

func safeTrove(t Trove, price uint64) {
	if t.Debt < LiquidationReserve || t.Debt-LiquidationReserve < MinNetDebt {
		panic(ErrBelowMinDebt)
	}
	if icr(t.Collateral, t.Debt, price) < MCRBps {
		panic(ErrBelowMCR)
	}
}
