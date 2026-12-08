package market

import "errors"

var (
	ErrParamLTV         = errors.New("market: need 0 < MaxLTV < LLTV < 1")
	ErrParamCloseFactor = errors.New("market: close factor must be between 10% and 100%")
	ErrParamLTVGap      = errors.New("market: LLTV must be at least 2 points above MaxLTV")
	ErrParamMinDebt     = errors.New("market: minimum debt must be between 0 and the borrow cap")
	ErrParamReserve     = errors.New("market: reserve factor above maximum")
	ErrParamCap         = errors.New("market: caps must not be negative")
	ErrParamBonus       = errors.New("market: LLTV * (1 + bonus) must stay below 1")

	ErrBadAddress             = errors.New("market: invalid address")
	ErrBadPrice               = errors.New("market: invalid oracle price")
	ErrZeroAssets             = errors.New("market: amount must be positive")
	ErrZeroShares             = errors.New("market: amount too small")
	ErrOverflow               = errors.New("market: amount overflows int64")
	ErrFrozen                 = errors.New("market: frozen")
	ErrPaused                 = errors.New("market: paused")
	ErrSupplyCap              = errors.New("market: supply cap reached")
	ErrBorrowCap              = errors.New("market: borrow cap reached")
	ErrCollateralCap          = errors.New("market: collateral cap reached")
	ErrLiquidity              = errors.New("market: insufficient liquidity")
	ErrNoPosition             = errors.New("market: no position")
	ErrInsufficientCollateral = errors.New("market: insufficient collateral")
	ErrUnhealthy              = errors.New("market: position would exceed its borrow limit")
	ErrMinDebt                = errors.New("market: a loan may not be left below the market's minimum debt; borrow more or repay in full")
	ErrHealthy                = errors.New("market: position is healthy")
)
