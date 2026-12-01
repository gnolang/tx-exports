package lendmath

// Share accounting for the savings side of the bank.
//
// Savers deposit WUSD and receive shares of the pool; interest credited to
// savers (SplitInterest's 90% cut) grows totalSupplied while totalShares
// stays put, so the share PRICE rises and savers earn without any per-user
// interest loop. This is the same mechanism ale_lend uses on the supply
// side, and the standard vault pattern generally.
//
// THE FIRST-DEPOSITOR (ROUNDING) ATTACK AND WHY IT IS DEAD HERE. In a bare
// share vault, an attacker can be the first depositor with 1 unit, then
// donate a large amount directly to the pool to spike the share price, so
// the next depositor's shares floor-round to zero and their deposit is
// stolen by rounding. Ledger O26 kills this structurally: the protocol seeds
// the pool with 1,000 WUSD (1e9 units) AT DEPLOY, and the seed shares are
// code-locked forever. The genesis 1:1 mint therefore always belongs to the
// protocol, no attacker can ever be the first depositor, and any donation
// rounds against a share supply of at least 1e9. The realm's locked-seed
// test and rounding-attack test (M7.3 exit criteria) prove the property on
// the live code; this file just supplies honest arithmetic to attack.
//
// ROUNDING DIRECTIONS. Both functions floor. Minting floors so the pool
// never hands out more shares than the deposit bought; redeeming floors so
// the pool never pays out more than the shares are worth. Both directions
// leave sub-unit dust INSIDE the pool, accruing to the remaining savers.
// The last saver out can therefore redeem a hair under the pool's full
// balance; the residue is bounded by rounding dust and belongs to nobody -
// the realm must not treat "pool balance == sum of claims" as an exact
// identity, only as "claims <= balance" (custody reconciliation, M7.3).

// SharesForDeposit returns the shares minted for a deposit of the given
// amount into a pool with the given totals.
//
// Genesis case (totalShares == 0): shares = amount, a 1:1 mint. Under O26
// this branch runs exactly once, for the protocol seed at deploy.
//
// Otherwise the deposit buys shares at the current price:
//
//	shares = amount * totalShares / totalSupplied     (floor)
//
// Overflow: amount * totalShares <= 1e9 * 2e9 = 2e18 < 9.22e18 (the bound
// is why MaxPoolTotalMicro caps totalShares too).
//
// Panics unless amount is a valid single-operation amount and the totals
// are valid pool totals. A pool with shares but zero supplied (or the
// reverse) is a broken state and panics rather than pricing off it.
func SharesForDeposit(amountMicroWUSD, totalShares, totalSuppliedMicroWUSD int64) int64 {
	MustValidAmount(amountMicroWUSD)
	MustValidTotal(totalShares)
	MustValidTotal(totalSuppliedMicroWUSD)
	if totalShares == 0 {
		if totalSuppliedMicroWUSD != 0 {
			panic("lendmath: pool has supplied WUSD but no shares")
		}
		return amountMicroWUSD
	}
	if totalSuppliedMicroWUSD == 0 {
		panic("lendmath: pool has shares but no supplied WUSD")
	}
	return amountMicroWUSD * totalShares / totalSuppliedMicroWUSD
}

// AmountForWithdraw returns the WUSD paid out for redeeming the given
// shares:
//
//	amount = shares * totalSupplied / totalShares     (floor)
//
// A full exit is exact by construction: with shares == totalShares the
// product divides evenly and returns totalSupplied, so the last saver out
// is never shortchanged by this function itself (only by dust that earlier
// floors left in the pool, which is already inside totalSupplied).
//
// Overflow: shares * totalSupplied <= 2e9 * 2e9 = 4e18 < 9.22e18.
//
// Panics on empty share supply (nothing to redeem against), invalid shares
// or totals, or shares exceeding the total (the realm tracks per-user
// balances and must never ask for more than a user holds - a caller asking
// is a bug worth a loud failure).
func AmountForWithdraw(shares, totalShares, totalSuppliedMicroWUSD int64) int64 {
	MustValidTotal(shares)
	MustValidTotal(totalShares)
	MustValidTotal(totalSuppliedMicroWUSD)
	if totalShares == 0 {
		panic("lendmath: cannot withdraw from an empty pool")
	}
	if shares > totalShares {
		panic("lendmath: shares exceed totalShares")
	}
	return shares * totalSuppliedMicroWUSD / totalShares
}
