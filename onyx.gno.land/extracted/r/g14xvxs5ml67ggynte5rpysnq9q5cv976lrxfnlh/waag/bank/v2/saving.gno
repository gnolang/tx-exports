package bank

// The savings pool: WUSD deposited for a share of protocol fees.
//
// Shares are a claim on poolWusdMicro. The share price is poolWusd/totalShares
// and only rises, because the only money that enters the pool is the fee cut
// from mints (cdpmath.SplitFeeMicroWUSD). A depositor gets shares floored; a
// withdrawal pays WUSD floored; both roundings favor the pool.
//
// While the pool has no shares, every fee goes to the reserve, so the first
// depositor cannot capture fees earned before they joined. DepositWUSD also
// enforces that rule defensively if it ever sees pool WUSD with no shares.
//
// Deposit and withdraw are price-free and allowed while paused and while the
// feed is frozen: they move no collateral and create no debt.

import (
	"strconv"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/cdpmath/v0"
)

// saverSharesOf returns an address's shares.
func saverSharesOf(who address) int64 {
	s, _ := saverShares.Get(who.String()).(int64)
	return s
}

// setSaverShares writes an address's share balance, removing zero rows.
func setSaverShares(who address, shares int64) {
	if shares <= 0 {
		saverShares.Remove(who.String())
		return
	}
	saverShares.Set(who.String(), int64(shares))
}

// DepositWUSD moves WUSD into the savings pool and mints shares at the
// current share price. The deposit must be at least 1 WUSD.
func DepositWUSD(cur realm, amountMicroWUSD int64) {
	who := requireUserCall(cur, "DepositWUSD")
	refuseSentCoins("DepositWUSD")
	cdpmath.MustValidAmount(amountMicroWUSD)

	// Defensive first-depositor rule: WUSD in the pool with no shares accrued
	// before any saver existed, so it belongs to the reserve, not to whoever
	// deposits first.
	if totalShares == 0 && poolWusdMicro > 0 {
		reserveWusdMicro += poolWusdMicro
		poolWusdMicro = 0
	}

	shares := cdpmath.SharesForDeposit(amountMicroWUSD, poolWusdMicro, totalShares)
	checkErr(ledger.Transfer(who, poolAddr, amountMicroWUSD))
	poolWusdMicro += amountMicroWUSD
	totalShares += shares
	setSaverShares(who, saverSharesOf(who)+shares)

	chain.Emit(
		DepositEvent,
		"saver", who.String(),
		"deposited_micro_wusd", strconv.FormatInt(amountMicroWUSD, 10),
		"shares", strconv.FormatInt(shares, 10),
		"pool_micro_wusd", strconv.FormatInt(poolWusdMicro, 10),
		"total_shares", strconv.FormatInt(totalShares, 10),
	)
}

// WithdrawWUSD burns shares and pays WUSD at the current share price,
// subject to the pool's balance (never the reserve). A full exit is exact.
func WithdrawWUSD(cur realm, shares int64) {
	who := requireUserCall(cur, "WithdrawWUSD")
	refuseSentCoins("WithdrawWUSD")
	if shares <= 0 {
		panic("bank v2: WithdrawWUSD shares must be positive")
	}
	held := saverSharesOf(who)
	if shares > held {
		panic("bank v2: cannot withdraw more shares than the address holds")
	}
	amount := cdpmath.AmountForWithdraw(shares, poolWusdMicro, totalShares)
	if amount > poolWusdMicro {
		panic("bank v2: withdrawal exceeds the pool balance")
	}
	if Token.BalanceOf(poolAddr) < amount {
		panic("bank v2: the pool address does not hold enough WUSD")
	}

	checkErr(ledger.Transfer(poolAddr, who, amount))
	poolWusdMicro -= amount
	totalShares -= shares
	setSaverShares(who, held-shares)

	chain.Emit(
		WithdrawEvent,
		"saver", who.String(),
		"withdrawn_micro_wusd", strconv.FormatInt(amount, 10),
		"shares", strconv.FormatInt(shares, 10),
		"pool_micro_wusd", strconv.FormatInt(poolWusdMicro, 10),
		"total_shares", strconv.FormatInt(totalShares, 10),
	)
}
