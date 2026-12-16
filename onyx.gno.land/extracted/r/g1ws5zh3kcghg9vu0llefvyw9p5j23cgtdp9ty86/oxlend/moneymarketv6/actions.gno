package moneymarketv6

import (
	"errors"

	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/health"
	"gno.land/p/g1ws5zh3kcghg9vu0llefvyw9p5j23cgtdp9ty86/oxlend/lending/shares"
)

// MintCollateral mints COLL tokens to the caller.
// Admin function for testing / token distribution.
func MintCollateral(cur realm, amount int64) error {
	if amount <= 0 {
		return errors.New("mint amount must be positive")
	}

	accrueInterest(cur)

	to := caller(cur)
	err := collateralLedger.Mint(to, amount)
	if err != nil {
		return err
	}

	return nil
}

// MintBorrow mints BORW tokens to the caller.
// Admin function for testing / token distribution.
func MintBorrow(cur realm, amount int64) error {
	if amount <= 0 {
		return errors.New("mint amount must be positive")
	}

	accrueInterest(cur)

	to := caller(cur)
	err := borrowLedger.Mint(to, amount)
	if err != nil {
		return err
	}

	return nil
}

// ApproveCollateral approves the moneymarket realm to spend COLL tokens on the caller's behalf.
// Required before calling Deposit.
func ApproveCollateral(cur realm, amount int64) error {
	if amount <= 0 {
		return errors.New("approve amount must be positive")
	}

	accrueInterest(cur)

	from := caller(cur)
	return collateralLedger.Approve(from, cur.Address(), amount)
}

// ApproveBorrow approves the moneymarket realm to spend BORW tokens on the caller's behalf.
// Required before calling Repay.
func ApproveBorrow(cur realm, amount int64) error {
	if amount <= 0 {
		return errors.New("approve amount must be positive")
	}

	accrueInterest(cur)

	from := caller(cur)
	return borrowLedger.Approve(from, cur.Address(), amount)
}

// Deposit deposits collateral tokens into the market and mints interest-bearing
// shares to the caller. The caller must have previously approved the moneymarket
// realm to spend `amount` of collateral tokens via the GRC20 Approve function.
//
// Steps:
//   1. Accrue interest
//   2. Transfer COLL from caller to the moneymarket realm (TransferFrom)
//   3. Mint shares to the caller
//
// Returns the number of shares minted, or an error.
func Deposit(cur realm, amount int64) (int64, error) {
	if amount <= 0 {
		return 0, errors.New("deposit amount must be positive")
	}

	accrueInterest(cur)

	from := caller(cur)

	// Pull COLL from the caller into the moneymarket realm.
	// The caller must have approved the moneymarket realm address as a spender.
	teller := getCollateralTeller(cur)
	err := teller.TransferFrom(0, cur, from, cur.Address(), amount)
	if err != nil {
		return 0, err
	}

	// Mint interest-bearing shares to the caller.
	sharesMinted, err := shares.MintShares(&collateralShares, &collateralState, from, amount)
	if err != nil {
		return 0, err
	}

	return sharesMinted, nil
}

// Withdraw withdraws underlying collateral by burning interest-bearing shares.
// The caller must have enough shares and, if the asset is used as collateral
// with outstanding borrows, the withdrawal must not push the position below
// the liquidation threshold.
//
// Steps:
//   1. Accrue interest
//   2. Compute underlying amount for the requested shares
//   3. If user has borrows, validate health factor stays above threshold
//   4. Burn shares from the caller
//   5. Transfer COLL from the moneymarket realm to the caller
//
// Returns the underlying amount withdrawn, or an error.
func Withdraw(cur realm, sharesToBurn int64) (int64, error) {
	if sharesToBurn <= 0 {
		return 0, errors.New("withdraw amount must be positive")
	}

	accrueInterest(cur)

	addr := caller(cur)

	currentShares := getUserCollateralShares(addr)
	if currentShares < sharesToBurn {
		return 0, errors.New("insufficient shares")
	}

	// Compute underlying value of shares to withdraw.
	price, err := getPrice()
	if err != nil {
		return 0, err
	}
	if price == 0 {
		return 0, errors.New("price unavailable")
	}

	underlying := shares.UnderlyingForShares(sharesToBurn, collateralState.ExchangeRate)
	if underlying == 0 {
		return 0, errors.New("shares too small to withdraw")
	}

	// If user has borrows, validate that withdrawal doesn't make position liquidatable.
	borrowerDebt := getUserBorrowValue(addr)
	if borrowerDebt > 0 {
		// Compute collateral value after withdrawal.
		remainingShares := currentShares - sharesToBurn
		collateralValAfter := getUserCollateralValue(addr, price)
		// Recompute collateral value with remaining shares manually
		// (getUserCollateralValue uses current shares, so adjust proportionally)
		if remainingShares == 0 {
			collateralValAfter = 0
		} else {
			collateralValAfter = safeMulDiv(
				shares.UnderlyingForShares(remainingShares, collateralState.ExchangeRate),
				price,
				priceScale,
			)
		}

		snap := health.PositionSnapshot{
			CollateralValue:       collateralValAfter,
			CollateralFactorBP:    collateralFactorBP,
			LiquidationThresholdBP: liquidationThresholdBP,
			BorrowValue:           borrowerDebt,
		}
		hf := health.HealthFactorBPS(snap)
		if health.IsLiquidatable(hf) {
			return 0, errors.New("withdrawal would make position liquidatable")
		}
	}

	// Burn shares from the caller.
	_, err = shares.RedeemShares(&collateralShares, &collateralState, addr, sharesToBurn)
	if err != nil {
		return 0, err
	}

	// Transfer COLL from the moneymarket realm to the caller.
	collTeller := getCollateralTeller(cur)
	err = collTeller.Transfer(0, cur, addr, underlying)
	if err != nil {
		return 0, err
	}

	return underlying, nil
}

// Borrow borrows borrow tokens against the caller's deposited collateral.
// The borrow is only allowed if the resulting position remains healthy
// (health factor >= liquidation threshold after borrowing).
//
// Steps:
//   1. Accrue interest
//   2. Compute max borrowable against collateral
//   3. Check requested amount <= max borrowable
//   4. Validate post-borrow health factor >= liquidation threshold
//   5. Update borrow index for the caller
//   6. Mint BORW tokens to the caller
//   7. Record the borrow principal
//
// Returns the amount borrowed, or an error.
func Borrow(cur realm, amount int64) (int64, error) {
	if amount <= 0 {
		return 0, errors.New("borrow amount must be positive")
	}

	accrueInterest(cur)

	addr := caller(cur)

	price, err := getPrice()
	if err != nil {
		return 0, err
	}
	if price == 0 {
		return 0, errors.New("price unavailable")
	}

	// Max borrowable against collateral (in borrow token value units).
	maxBorrowVal := maxBorrow(addr, price)
	if amount > maxBorrowVal {
		return 0, errors.New("borrow exceeds max borrowable")
	}

	// Update the caller's borrow index to the current index before adding new debt.
	rawIndex := userLastBorrowIndex.Get(addr.String())
	var userIndex int64
	if rawIndex == nil {
		userIndex = borrowIndex
	} else {
		userIndex = rawIndex.(int64)
	}
	if userIndex == 0 {
		userIndex = Ray
	}

	// Accrue interest on existing borrow principal: principal * borrowIndex / userIndex
	principal := getUserBorrowPrincipal(addr)
	accruedDebt := safeMulDiv(principal, borrowIndex, userIndex)

	// New total debt value after borrowing `amount`
	newDebtVal := accruedDebt + amount
	if newDebtVal > maxBorrowVal {
		return 0, errors.New("borrow would exceed max borrowable after interest accrual")
	}

	// Validate post-borrow health factor >= liquidation threshold.
	// Aave V3 requires HF > 1.0 (liquidation threshold) before allowing borrow.
	newCollateralVal := getUserCollateralValue(addr, price)
	snap := health.PositionSnapshot{
		CollateralValue:       newCollateralVal,
		CollateralFactorBP:    collateralFactorBP,
		LiquidationThresholdBP: liquidationThresholdBP,
		BorrowValue:           newDebtVal,
	}
	newHF := health.HealthFactorBPS(snap)
	if health.IsLiquidatable(newHF) {
		return 0, errors.New("borrow would make position liquidatable")
	}

	// Mint BORW tokens to the caller.
	err = borrowLedger.Mint(addr, amount)
	if err != nil {
		return 0, err
	}

	// Update borrow state.
	newPrincipal := principal + amount
	setUserBorrowPrincipal(addr, newPrincipal)
	totalBorrow += amount
	userLastBorrowIndex.Set(addr.String(), borrowIndex)

	return amount, nil
}

// Repay repays borrow tokens owed by the caller. The caller must have previously
// approved the moneymarket realm to spend `amount` of borrow tokens.
//
// Steps:
//   1. Accrue interest
//   2. Transfer BORW from caller to the moneymarket realm (TransferFrom)
//   3. Burn the repaid BORW tokens
//   4. Update borrow balances
//
// Returns the amount repaid, or an error.
func Repay(cur realm, amount int64) (int64, error) {
	if amount <= 0 {
		return 0, errors.New("repay amount must be positive")
	}

	accrueInterest(cur)

	addr := caller(cur)

	principal := getUserBorrowPrincipal(addr)
	if principal == 0 {
		return 0, errors.New("no borrow principal to repay")
	}

	// Cap repayment at outstanding principal.
	if amount > principal {
		amount = principal
	}

	// Pull BORW from the caller into the moneymarket realm.
	teller := getBorrowTeller(cur)
	err := teller.TransferFrom(0, cur, addr, cur.Address(), amount)
	if err != nil {
		return 0, err
	}

	// Burn the repaid BORW tokens.
	err = borrowLedger.Burn(cur.Address(), amount)
	if err != nil {
		return 0, err
	}

	// Update borrow state.
	newPrincipal := principal - amount
	setUserBorrowPrincipal(addr, newPrincipal)
	totalBorrow -= amount

	return amount, nil
}

// Liquidate liquidates an under-collateralized position. The liquidator repays
// up to the close factor of the borrower's debt and receives collateral at a
// discount (liquidation incentive).
//
// Close factor is dynamic (Aave V3 style):
//   - HF > 0.95: close factor = 50%
//   - HF <= 0.95: close factor = 100%
//
// Steps:
//   1. Accrue interest
//   2. Check the borrower is liquidatable (health factor < 1.0)
//   3. Compute max repay amount (dynamic close factor)
//   4. Transfer BORW from liquidator to moneymarket realm
//   5. Transfer COLL collateral from moneymarket realm to liquidator (with incentive)
//   6. Burn repaid BORW
//   7. Update borrow balances
//
// Returns the amount of debt repaid, or an error.
func Liquidate(cur realm, borrower address) (int64, error) {
	accrueInterest(cur)

	liquidator := caller(cur)

	if borrower == liquidator {
		return 0, errors.New("cannot liquidate yourself")
	}

	if !isLiquidatable(borrower) {
		return 0, errors.New("borrower is not liquidatable")
	}

	hf := getUserHealthFactor(borrower)
	if hf == 0 {
		return 0, errors.New("borrower has no collateral value")
	}

	price, err := getPrice()
	if err != nil {
		return 0, err
	}
	if price == 0 {
		return 0, errors.New("price unavailable")
	}

	borrowerDebt := getUserBorrowValue(borrower)
	if borrowerDebt == 0 {
		return 0, errors.New("borrower has no debt")
	}

	// Dynamic close factor based on health factor severity.
	closeFactor := dynamicCloseFactor(hf)

	// Max repay value limited by close factor.
	maxRepayVal := health.LiquidationRepayAmount(borrowerDebt, closeFactor)
	if maxRepayVal == 0 {
		return 0, errors.New("close factor too small")
	}
	if maxRepayVal > borrowerDebt {
		maxRepayVal = borrowerDebt
	}

	// Convert repay value to borrow token amount.
	// Since BORW is the numeraire, repayValue == repayAmount.
	repayAmount := maxRepayVal
	if repayAmount == 0 {
		repayAmount = 1
	}

	// Pull BORW from the liquidator into the moneymarket realm.
	teller := getBorrowTeller(cur)
	err = teller.TransferFrom(0, cur, liquidator, cur.Address(), repayAmount)
	if err != nil {
		return 0, err
	}

	// Burn the repaid BORW tokens.
	err = borrowLedger.Burn(cur.Address(), repayAmount)
	if err != nil {
		return 0, err
	}

	// Reduce borrower's principal proportionally.
	borrowerPrincipal := getUserBorrowPrincipal(borrower)
	repaidPrincipal := repayAmount
	if repaidPrincipal > borrowerPrincipal {
		repaidPrincipal = borrowerPrincipal
	}
	newBorrowerPrincipal := borrowerPrincipal - repaidPrincipal
	setUserBorrowPrincipal(borrower, newBorrowerPrincipal)
	totalBorrow -= repaidPrincipal

	// Compute collateral to seize: repayAmount * price * (1 + incentive) / priceScale
	// price is BORW per COLL in priceScale units, so collateralSeized = repayAmount * (1 + incentive) / priceScale
	// Wait: repayAmount BORW * (1 COLL / price BORW) * (1 + incentive) = repayAmount * (1 + incentive) / price COLL
	// But price is in priceScale units, so: collateralSeized = repayAmount * priceScale * (1 + incentive) / price
	incentiveFactor := BPDenom + liquidationIncentiveBP
	collateralSeized := safeMulDiv(repayAmount, priceScale, price)
	if collateralSeized == 0 {
		collateralSeized = 1
	}
	collateralSeized = safeMulDiv(collateralSeized, incentiveFactor, BPDenom)

	borrowerShares := getUserCollateralShares(borrower)
	if collateralSeized > borrowerShares {
		collateralSeized = borrowerShares
	}
	if collateralSeized == 0 {
		return 0, errors.New("no collateral available to seize")
	}

	// Transfer COLL from moneymarket realm to liquidator.
	collTeller := getCollateralTeller(cur)
	err = collTeller.Transfer(0, cur, liquidator, collateralSeized)
	if err != nil {
		return 0, err
	}

	// Burn the seized shares from the borrower.
	_, err = shares.RedeemShares(&collateralShares, &collateralState, borrower, collateralSeized)
	if err != nil {
		return 0, err
	}

	return repayAmount, nil
}
