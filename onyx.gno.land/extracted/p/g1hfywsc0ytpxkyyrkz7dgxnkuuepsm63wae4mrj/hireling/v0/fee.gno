package hireling

import "math"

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
// MinDisputeDeposit).
func DisputeDeposit(price int64) int64 {
	// TODO(#12): awaiting Ancung: price <= 0 is undecided (today it returns
	// MinDisputeDeposit).
	if price <= 0 {
		return MinDisputeDeposit
	}
	d := mulBps(price, DisputeDepositBps)
	if d < MinDisputeDeposit {
		return MinDisputeDeposit
	}
	return d
}

// OwnerSlash is min(SlashJobMultiplier * price, selfStake). Negative input
// panics.
func OwnerSlash(price, selfStake int64) int64 {
	if price < 0 || selfStake < 0 {
		panic("hireling: negative input")
	}
	if price > math.MaxInt64/SlashJobMultiplier {
		return selfStake
	}
	s := SlashJobMultiplier * price
	if s > selfStake {
		return selfStake
	}
	return s
}
