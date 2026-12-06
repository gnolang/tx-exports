// Package gnoswap_adapter implements the Anthesis venue.Venue interface against
// the live GnoSwap router proxy (gno.land/r/gnoswap/router) on onyx-1.
package gnoswap_adapter

import (
	"chain"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/venue"
)

const (
	// Canonical onyx-1 addresses/paths.
	RouterPkgPath  = "gno.land/r/gnoswap/router"
	WugnotTokenKey = "gno.land/r/gnoland/wugnot.wugnot"
	GnsTokenKey    = "gno.land/r/gnoswap/gns.GNS"

	DefaultPoolFee uint32 = 3000
	DefaultDeadlineSec    = int64(300)
)

var (
	admin       address
	adapterAddr address
	routerAddr  address
	pairFees    = avl.NewTree() // canonical "tokenA:tokenB" -> uint32
	swapCount   uint64
)

func init(cur realm) {
	admin = cur.Previous().Address()
	adapterAddr = cur.Address()
	routerAddr = chain.PackageAddress(RouterPkgPath)
	pairFees.Set(canonicalPairKey(WugnotTokenKey, GnsTokenKey), DefaultPoolFee)
}

// gnoSwapVenue is an immutable zero-field value type implementing venue.Venue.
// Keeping no mutable fields on the exported venue value ensures callers cannot
// mutate adapter state through an interface reference.
type gnoSwapVenue struct{}

// NewVenue returns the stateless Venue handle bound to this GnoSwap adapter.
func NewVenue() venue.Venue {
	return gnoSwapVenue{}
}

// GetAdapterAddress returns this realm's address (used by callers when granting
// exact per-trade GRC20 allowances before invoking Swap).
func GetAdapterAddress() address {
	return adapterAddr
}

// GetRouterAddress returns the derived package address of gno.land/r/gnoswap/router.
func GetRouterAddress() address {
	return routerAddr
}

// SetPairFee configures the GnoSwap pool fee tier (e.g. 500, 3000, 10000) for
// an unordered token pair. Restricted to the adapter admin.
func SetPairFee(cur realm, tokenA, tokenB string, fee uint32) {
	if cur.Previous().Address() != admin {
		panic("gnoswap_adapter: admin only")
	}
	if tokenA == "" || tokenB == "" || tokenA == tokenB {
		panic("gnoswap_adapter: invalid token pair")
	}
	if fee != 100 && fee != 500 && fee != 3000 && fee != 10000 {
		panic("gnoswap_adapter: unsupported GnoSwap fee tier")
	}
	pairFees.Set(canonicalPairKey(tokenA, tokenB), fee)
}

// GetPairFee returns the configured fee tier for tokenA/tokenB (defaulting to 3000).
func GetPairFee(tokenA, tokenB string) uint32 {
	val := pairFees.Get(canonicalPairKey(tokenA, tokenB))
	if val == nil {
		return DefaultPoolFee
	}
	return val.(uint32)
}

// BuildSingleHopRoute formats a directed GnoSwap route string: "tokenIn:tokenOut:fee".
func BuildSingleHopRoute(tokenIn, tokenOut string, fee uint32) string {
	if tokenIn == "" || tokenOut == "" || tokenIn == tokenOut {
		panic("gnoswap_adapter: invalid route tokens")
	}
	return tokenIn + ":" + tokenOut + ":" + strconv.FormatUint(uint64(fee), 10)
}

// Quote queries gno.land/r/gnoswap/router.DrySwapRoute without mutating state.
func (gnoSwapVenue) Quote(tokenIn, tokenOut string, amountIn int64) (int64, error) {
	if amountIn <= 0 {
		return 0, errors.New("gnoswap_adapter: amountIn must be positive")
	}
	if tokenIn == "" || tokenOut == "" || tokenIn == tokenOut {
		return 0, errors.New("gnoswap_adapter: invalid token pair")
	}
	fee := GetPairFee(tokenIn, tokenOut)
	route := BuildSingleHopRoute(tokenIn, tokenOut, fee)

	_, outStr, err := router.DrySwapRoute(
		tokenIn,
		tokenOut,
		strconv.FormatInt(amountIn, 10),
		"EXACT_IN",
		route,
		"100",
		"0",
	)
	if err != nil {
		return 0, err
	}
	outAmt, parseErr := strconv.ParseInt(outStr, 10, 64)
	if parseErr != nil || outAmt <= 0 {
		return 0, errors.New("gnoswap_adapter: invalid quote output")
	}
	return outAmt, nil
}

// Swap executes an exact-input single-hop swap through gno.land/r/gnoswap/router.
//
// Flow:
//  1. Pull exact amountIn from caller (cur.Previous().Address()) into adapterAddr.
//  2. Set exact per-trade Approve allowance on routerAddr (never unlimited).
//  3. Call router.ExactInSingleSwapRoute(cross(cur), ...) with minAmountOut & deadline.
//  4. Clear any residual router allowance back to 0.
//  5. Transfer actual output received from adapterAddr directly to recipient.
func (gnoSwapVenue) Swap(cur realm, tokenIn, tokenOut string, amountIn, minAmountOut int64, recipient address) (int64, error) {
	if amountIn <= 0 || minAmountOut <= 0 {
		return 0, errors.New("gnoswap_adapter: amounts must be positive")
	}
	if tokenIn == "" || tokenOut == "" || tokenIn == tokenOut {
		return 0, errors.New("gnoswap_adapter: invalid token pair")
	}
	if !recipient.IsValid() || recipient == address("") {
		return 0, errors.New("gnoswap_adapter: invalid recipient")
	}

	payer := cur.Previous().Address()
	fee := GetPairFee(tokenIn, tokenOut)
	route := BuildSingleHopRoute(tokenIn, tokenOut, fee)
	deadline := time.Now().Unix() + DefaultDeadlineSec

	// 1. Pull exact input from calling vault sub-realm into adapter custody.
	grc20reg.TransferFrom(0, cur, tokenIn, payer, adapterAddr, amountIn)

	// 2. Grant exact per-trade approval to router proxy address.
	grc20reg.Approve(0, cur, tokenIn, routerAddr, amountIn)

	// 3. Execute atomic single-hop swap on GnoSwap.
	_, outStr := router.ExactInSingleSwapRoute(
		cross(cur),
		tokenIn,
		tokenOut,
		strconv.FormatInt(amountIn, 10),
		route,
		strconv.FormatInt(minAmountOut, 10),
		"0",
		deadline,
		"",
	)

	// 4. Reset residual router allowance to zero.
	grc20reg.Approve(0, cur, tokenIn, routerAddr, 0)

	actualOut, parseErr := strconv.ParseInt(outStr, 10, 64)
	if parseErr != nil || actualOut < minAmountOut {
		return 0, ufmt.Errorf("gnoswap_adapter: output %q below minAmountOut %d", outStr, minAmountOut)
	}

	// 5. Deliver net output to vault treasury recipient.
	grc20reg.Transfer(0, cur, tokenOut, recipient, actualOut)
	swapCount++

	chain.Emit(
		"GnoSwapExecuted",
		"payer", payer.String(),
		"recipient", recipient.String(),
		"tokenIn", tokenIn,
		"tokenOut", tokenOut,
		"amountIn", strconv.FormatInt(amountIn, 10),
		"amountOut", strconv.FormatInt(actualOut, 10),
		"route", route,
	)
	return actualOut, nil
}

// Render displays adapter metadata and configured GnoSwap routes on gnoweb.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Anthesis GnoSwap Adapter\n\n")
	b.WriteString("Stateless DEX execution adapter bridging Anthesis vaults to `gno.land/r/gnoswap/router`.\n\n")
	b.WriteString("| Field | Value |\n| :--- | :--- |\n")
	b.WriteString(ufmt.Sprintf("| **Adapter Address** | `%s` |\n", adapterAddr.String()))
	b.WriteString(ufmt.Sprintf("| **GnoSwap Router** | `%s` (`%s`) |\n", RouterPkgPath, routerAddr.String()))
	b.WriteString(ufmt.Sprintf("| **Default Pair** | `%s` <-> `%s` (fee `%d`) |\n", WugnotTokenKey, GnsTokenKey, GetPairFee(WugnotTokenKey, GnsTokenKey)))
	b.WriteString(ufmt.Sprintf("| **Executed Swaps** | %d |\n", swapCount))
	return b.String()
}

func canonicalPairKey(tokenA, tokenB string) string {
	if tokenA > tokenB {
		tokenA, tokenB = tokenB, tokenA
	}
	return tokenA + ":" + tokenB
}
