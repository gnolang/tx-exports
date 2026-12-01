package bank

// The savings side: savers deposit WUSD and hold shares of the pool; the
// 90% saver cut of accrued interest (lendmath.SplitInterest) grows
// totalSupplied while shares stay put, so the share PRICE is the interest
// mechanism - no per-user crediting loop, ever. Both entries here are
// price-free (no oracle involvement), which is why they stay open even while
// the feed is frozen: money the bank already owes is never held hostage.

import (
	"strconv"

	"chain"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
)

// Deposit puts the caller's WUSD into the savings pool and mints shares at
// the current price. The dollars move from the caller's own token balance
// into the pool's custody inside the bank's own ledger - the caller invoked
// Deposit knowingly (direct-user-call guard), which is the same trust shape
// foo20's wrappers have.
//
// Open while the feed is frozen: minting shares prices nothing.
func Deposit(cur realm, amountMicroWUSD int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Deposit requires a direct user call")
	}
	refuseSentCoins("Deposit")
	lendmath.MustValidAmount(amountMicroWUSD)
	accrue()

	who := caller.Address()
	if Token.BalanceOf(who) < amountMicroWUSD {
		panic("bank: insufficient WUSD balance - the faucet mints test dollars: " +
			"bank.Faucet(amount)")
	}

	// Price the deposit BEFORE any state moves; SharesForDeposit validates
	// the totals it is given. The seed (O26) guarantees totalShares >= 1e9
	// here, so the genesis 1:1 branch never runs for a user and the
	// rounding attack has no first deposit to own.
	shares := lendmath.SharesForDeposit(amountMicroWUSD, totalShares, totalSupplied)
	if shares <= 0 {
		panic("bank: deposit is too small to mint even one share at the current share price")
	}
	newSupplied := totalSupplied + amountMicroWUSD
	newShares := totalShares + shares
	lendmath.MustValidTotal(newSupplied)
	lendmath.MustValidTotal(newShares)

	moveWUSD(who, poolAddr, amountMicroWUSD)

	totalSupplied = newSupplied
	totalShares = newShares
	setSaverShares(who, saverSharesOf(who)+shares)

	chain.Emit(
		DepositEvent,
		"saver", who.String(),
		"amount_micro_wusd", strconv.FormatInt(amountMicroWUSD, 10),
		"shares_minted", strconv.FormatInt(shares, 10),
		"total_supplied", strconv.FormatInt(totalSupplied, 10),
		"total_shares", strconv.FormatInt(totalShares, 10),
	)
}

// Withdraw burns the caller's savings shares and pays out their WUSD value
// at the current share price. ALWAYS open, frozen feed or not: this is the
// exit promise ("withdraw what you own"), the same rule the demo vault
// proved. The only refusal is honest illiquidity: if borrowers hold the
// pool's dollars, the payout waits for repayments - the bank never pays a
// saver with dollars it does not have, and never prints new ones to cover
// an exit (O26: borrowing, not minting, is what moves pool dollars).
func Withdraw(cur realm, shares int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Withdraw requires a direct user call")
	}
	refuseSentCoins("Withdraw")
	if shares <= 0 {
		panic("bank: withdraw a positive number of shares")
	}
	lendmath.MustValidTotal(shares)
	accrue()

	who := caller.Address()
	bal := saverSharesOf(who)
	if shares > bal {
		panic("bank: not enough saver shares (hold " + strconv.FormatInt(bal, 10) + ")")
	}

	amount := lendmath.AmountForWithdraw(shares, totalShares, totalSupplied)
	if amount <= 0 {
		panic("bank: those shares redeem for nothing - dust stays in the pool for the remaining savers")
	}
	if amount > poolCash() {
		panic("bank: the pool holds " + strconv.FormatInt(poolCash(), 10) +
			" micro-WUSD of liquidity right now - withdraw less, or wait for repayments")
	}

	moveWUSD(poolAddr, who, amount)

	setSaverShares(who, bal-shares)
	totalShares -= shares
	totalSupplied -= amount

	chain.Emit(
		WithdrawEvent,
		"saver", who.String(),
		"shares_burned", strconv.FormatInt(shares, 10),
		"amount_micro_wusd", strconv.FormatInt(amount, 10),
		"total_supplied", strconv.FormatInt(totalSupplied, 10),
		"total_shares", strconv.FormatInt(totalShares, 10),
	)
}
