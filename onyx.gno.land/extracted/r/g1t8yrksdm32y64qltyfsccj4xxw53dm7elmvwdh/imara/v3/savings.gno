package imara

import (
	"chain"
	"chain/runtime"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/mathx/v1"
	"gno.land/p/nt/avl/v0"
)

const SavingsVirtualOffset uint64 = 1000000
const SavingsMinHistoryBlocks uint64 = 22600
const SavingsBlocksPerYear uint64 = 8249000

var savingsShares avl.Tree
var totalSavingsShares uint64
var savingsLaunchHeight int64
var totalSavingsFees uint64

func SavingsTotalFees() uint64 { return totalSavingsFees }
func SavingsSharePrice() uint64 {
	return assetsForShares(1000000, SavingsAssets(), totalSavingsShares)
}

func savingsRateBps(sharePrice, elapsed uint64) (uint64, bool) {
	if elapsed < SavingsMinHistoryBlocks || sharePrice < 1000000 {
		return 0, false
	}
	// 8,249,000 * 10,000 / 1,000,000 = 82,490; no rounded intermediate.
	return mathx.MulDiv(sharePrice-1000000, SavingsBlocksPerYear/100, elapsed)
}

func savingsRateText() string {
	elapsed := runtime.ChainHeight() - savingsLaunchHeight
	if elapsed < int64(SavingsMinHistoryBlocks) {
		return "not enough history (below 22,600 blocks); realised, not a promise"
	}
	rate, ok := savingsRateBps(SavingsSharePrice(), uint64(elapsed))
	if !ok {
		return "— (rate outside display range); realised, not a promise"
	}
	fraction := u(rate % 100)
	if rate%100 < 10 {
		fraction = "0" + fraction
	}
	return u(rate/100) + "." + fraction + "% (realised, not a promise)"
}

// L-2 fix: a borrow fee reaches savers gradually over SavingsVestBlocks
// (about 24 hours), so depositing just before a large borrow and leaving just
// after earns only a sliver of its fee.
const SavingsVestBlocks int64 = 24 * BlocksPerHour

var (
	savingsVestBlocks int64 // SavingsVestBlocks in deployed instances; 0 only in the inherited tests
	vestAmount        uint64
	vestHeight        int64
	vestEnd           int64
)

func resetVesting() {
	savingsVestBlocks, vestAmount, vestHeight, vestEnd = SavingsVestBlocks, 0, 0, 0
}

// unvested is the part of past fees still being released at height now.
func unvested(now int64) uint64 {
	if vestAmount == 0 || now >= vestEnd || vestEnd <= vestHeight {
		return 0
	}
	if now <= vestHeight {
		return vestAmount
	}
	return mulDivUp(vestAmount, uint64(vestEnd-now), uint64(vestEnd-vestHeight))
}

func mintSavingsFee(cur realm, fee, total uint64) {
	if savingsVestBlocks > 0 && fee > 0 {
		// The new end is the amount-weighted mix of the old end and a fresh 24
		// hours, so a stream of tiny fees cannot keep postponing older ones.
		now := runtime.ChainHeight()
		old := unvested(now)
		left := int64(0)
		if vestEnd > now {
			left = vestEnd - now
		}
		total := add(old, fee)
		weighted := mulDiv(old, uint64(left), total) + mulDiv(fee, uint64(savingsVestBlocks), total)
		vestAmount, vestHeight, vestEnd = total, now, now+int64(weighted)+1
	}
	mint(cur, savingsAddress, fee)
	totalSavingsFees = total
	chain.Emit("savings_fee", "amount", u(fee), "total_fees", u(totalSavingsFees))
}

// SavingsAssets is what savers' shares are worth now: the vault's IMD minus fees
// still being released.
func SavingsAssets() uint64 {
	bal, held := BalanceOf(savingsAddress), unvested(runtime.ChainHeight())
	if held > bal {
		return 0
	}
	return bal - held
}
func SavingsShares() uint64 { return totalSavingsShares }
func SavingsSharesOf(who address) uint64 {
	v := savingsShares.Get(string(who))
	if v == nil {
		return 0
	}
	return v.(uint64)
}

func sharesForDeposit(amount, assets, shares uint64) uint64 {
	return mulDiv(amount, addUint(shares, SavingsVirtualOffset), addUint(assets, SavingsVirtualOffset))
}

func assetsForShares(amount, assets, shares uint64) uint64 {
	return mulDiv(amount, addUint(assets, SavingsVirtualOffset), addUint(shares, SavingsVirtualOffset))
}

func setSavingsShares(who address, shares uint64) {
	if shares == 0 {
		savingsShares.Remove(string(who))
		return
	}
	savingsShares.Set(string(who), shares)
}

func DepositSavings(cur realm, amount uint64) uint64 {
	noSend(cur)
	positive(amount)
	who := cur.Previous().Address()
	requireIMD(who, amount)
	assets := SavingsAssets()
	shares := sharesForDeposit(amount, assets, totalSavingsShares)
	if shares == 0 {
		panic(ErrAmountZero)
	}
	next := add(SavingsSharesOf(who), shares)
	total := add(totalSavingsShares, shares)
	add(assets, amount)
	setSavingsShares(who, next)
	totalSavingsShares = total
	moveIMD(cur, who, savingsAddress, amount)
	chain.Emit("savings_deposit", "owner", string(who), "assets", u(amount), "shares", u(shares), "total_assets", u(SavingsAssets()), "total_shares", u(totalSavingsShares))
	return shares
}

// The argument is sIMD shares, not assets. Both conversions round down in
// the vault's favour. ERR_INSUFFICIENT_IMD also denotes insufficient shares.
func WithdrawSavings(cur realm, shares uint64) uint64 {
	noSend(cur)
	positive(shares)
	who := cur.Previous().Address()
	owned := SavingsSharesOf(who)
	if shares > owned {
		panic(ErrInsufficientIMD)
	}
	assets := assetsForShares(shares, SavingsAssets(), totalSavingsShares)
	if assets > SavingsAssets() {
		panic(ErrMath)
	}
	setSavingsShares(who, owned-shares)
	totalSavingsShares -= shares
	moveIMD(cur, savingsAddress, who, assets)
	chain.Emit("savings_withdraw", "owner", string(who), "assets", u(assets), "shares", u(shares), "total_assets", u(SavingsAssets()), "total_shares", u(totalSavingsShares))
	return assets
}
