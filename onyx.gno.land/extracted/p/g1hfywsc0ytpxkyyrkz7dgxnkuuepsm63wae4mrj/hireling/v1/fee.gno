package hireling

// mulBps returns floor(x * bps / 10000) for x >= 0 without overflowing int64
// (NFR-04): x = q*10000 + r, so x*bps/10000 = q*bps + r*bps/10000.
func mulBps(x, bps int64) int64 {
	return (x/10_000)*bps + (x%10_000)*bps/10_000
}

// SplitFee splits a job price (PRD 5.1). The voucher and treasury parts are
// floors; the rounding remainder goes to the owner, so the parts always sum to
// price. It panics if price <= 0.
func SplitFee(price int64) (owner, vouchers, treasury int64) {
	if price <= 0 {
		panic("hireling: price must be positive")
	}
	vouchers = mulBps(price, FeeVoucherBps)
	treasury = mulBps(price, FeeTreasuryBps)
	owner = price - vouchers - treasury
	return owner, vouchers, treasury
}

// DisputeDeposit is max(price * DisputeDepositBps / 10000 (floor),
// MinDisputeDeposit). It panics if price <= 0.
func DisputeDeposit(price int64) int64 {
	if price <= 0 {
		panic("hireling: price must be positive")
	}
	d := mulBps(price, DisputeDepositBps)
	if d < MinDisputeDeposit {
		return MinDisputeDeposit
	}
	return d
}
