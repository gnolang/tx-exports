// Package venue defines the stateless execution-venue and operator interfaces
// shared across Anthesis vaults, DEX adapters, and Phase 2 automated strategy
// realms.
package venue

// Venue abstracts an on-chain liquidity venue capable of quoting and executing
// single-hop or routed token swaps.
//
// In Phase 1, gnoswap_adapter implements Venue against gno.land/r/gnoswap/router.
// Unit tests inject a deterministic MockVenue implementing this exact interface.
type Venue interface {
	// Quote returns the expected output amount for swapping amountIn of tokenIn
	// into tokenOut without mutating on-chain state.
	Quote(tokenIn, tokenOut string, amountIn int64) (amountOut int64, err error)

	// Swap executes an exact-input swap from tokenIn to tokenOut, enforcing
	// minAmountOut slippage protection and delivering output tokens to recipient.
	//
	// Callers must pass cross(cur) (or cross(sub)) so the venue realm executes
	// inside its own isolated realm frame and pulls approved input funds from
	// cur.Previous().Address().
	Swap(cur realm, tokenIn, tokenOut string, amountIn, minAmountOut int64, recipient address) (amountOut int64, err error)
}
