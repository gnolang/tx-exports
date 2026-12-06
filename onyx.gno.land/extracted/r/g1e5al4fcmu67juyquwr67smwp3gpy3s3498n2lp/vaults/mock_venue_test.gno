package vaults

import (
	"errors"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
)

// mockVenue is a deterministic in-memory Venue used exclusively in local tests.
// It uses real grc20 tokens registered in grc20reg so vaults exercises genuine
// cur.Sub allowances and cross-frame transfers.
type mockVenue struct {
	// quotePerBaseE6 defines how many quote base-units equal 1_000_000 base
	// units. Example: 4_000_000 means 1 wugnot buys 4 GNS (1e6 : 4e6).
	quotePerBaseE6 int64
	// swapSlippageBps degrades actual Swap output relative to Quote to simulate
	// adverse execution / MEV / thin liquidity.
	swapSlippageBps int64
	// skipMinOutCheck tests vaults' own defense-in-depth post-swap minOut check.
	skipMinOutCheck bool

	baseKey     string
	quoteKey    string
	baseLedger  *grc20.PrivateLedger
	quoteLedger *grc20.PrivateLedger
}

func (m *mockVenue) Quote(tokenIn, tokenOut string, amountIn int64) (int64, error) {
	if amountIn <= 0 {
		return 0, errors.New("mockVenue: amountIn must be positive")
	}
	if m.quotePerBaseE6 <= 0 {
		return 0, errors.New("mockVenue: invalid rate")
	}
	if tokenIn == m.baseKey && tokenOut == m.quoteKey {
		return vaultmath.MulDivDown(amountIn, m.quotePerBaseE6, 1_000_000), nil
	}
	if tokenIn == m.quoteKey && tokenOut == m.baseKey {
		return vaultmath.MulDivDown(amountIn, 1_000_000, m.quotePerBaseE6), nil
	}
	return 0, errors.New("mockVenue: unsupported pair")
}

func (m *mockVenue) Swap(cur realm, tokenIn, tokenOut string, amountIn, minAmountOut int64, recipient address) (int64, error) {
	quoted, err := m.Quote(tokenIn, tokenOut, amountIn)
	if err != nil {
		return 0, err
	}
	actualOut := quoted
	if m.swapSlippageBps > 0 {
		actualOut = vaultmath.MulDivDown(quoted, vaultmath.BPSDenominator-m.swapSlippageBps, vaultmath.BPSDenominator)
	}
	if !m.skipMinOutCheck && actualOut < minAmountOut {
		return 0, errors.New("mockVenue: slippage limit exceeded")
	}

	// Pull approved input tokens from caller (sub-realm treasury) to host realm
	// address, simulating router consumption.
	payer := cur.Previous().Address()
	grc20reg.TransferFrom(0, cur, tokenIn, payer, cur.Address(), amountIn)

	// Mint output directly to recipient to represent pool output delivery.
	switch tokenOut {
	case m.baseKey:
		if err := m.baseLedger.Mint(recipient, actualOut); err != nil {
			return 0, err
		}
	case m.quoteKey:
		if err := m.quoteLedger.Mint(recipient, actualOut); err != nil {
			return 0, err
		}
	default:
		return 0, errors.New("mockVenue: unknown output token")
	}
	return actualOut, nil
}
