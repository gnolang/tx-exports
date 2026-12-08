// Package xanpad_pool is the Xanpad bonding-curve pool template
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// This file is a TEMPLATE. The deployer (deploy/deploy-xanpad.py)
// copies it per launch and substitutes the marked lines:
//
//	const symbol = "TEST"           — the token's symbol (uppercased)
//	var tokenKey = "..."            — the grc20reg key of the token realm
//	var creatorAddr = address("...") — the token creator (from the launch request)
//
// The template's own defaults describe a test token so the package
// still passes `gno test` unmodified.
//
// One pool is deployed per launched token, alongside its token realm.
// The pool holds the token's full supply (1,000,000,000 whole tokens
// = 1e15 base units, minted to the pool at token deploy) plus the
// GNOT backing, and trades the REAL GRC20 coin against a
// constant-product bonding curve with virtual reserves
// (30 GNOT + 1,000,000,000 whole tokens), the same curve math as
// Erase Launchpad v2 (proven exact: buy 1 GNOT → 31,945,788 whole
// tokens; round trip costs exactly the two 1% fees).
//
// The pool never imports the token realm: it resolves the coin
// through the GRC20 registry (grc20reg) by key and moves it with a
// RealmTeller (same pattern as TavernSwap with ALE/GNS). Users
// approve the pool first, then Sell pulls their tokens with
// TransferFrom; Buys pay tokens with Transfer.
//
// Curve accounting is in WHOLE tokens (identical to v2); the GRC20
// boundary converts whole units ↔ base units (×1,000,000). Sells
// must be whole-token amounts (base units divisible by 1e6) so no
// dust is ever stranded in the pool.
//
// Every trade pushes an event to the v2 registry (xanpad_registry_v2),
// which keeps the read-model (live stats + trade feed). The pool
// self-registers as the trade pusher for its symbol at init. The
// platform half of the 1% fee is forwarded to the registry on every
// trade; creator fees stay in the pool and are claimable by the
// token creator (ClaimCreatorFees).
//
// Security notes:
//   - Every state-changing entry requires cur.Previous().IsUserCall()
//     and reads payment only from unsafe.OriginSend() (GNOT) or from
//     an allowance the caller granted (tokens).
//   - GNOT leaves the pool only through sendGnot, after all state
//     is updated; tokens leave only through the teller.
//   - Getters return values, never pointers to internal state.
//   - Render shows only numbers and bech32 addresses.
package xanpad_pool_v2_komodo

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
	registry "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_registry_v2"
	"gno.land/r/nt/grc20reg/v0"
)

// Pool parameters (curve math identical to Erase Launchpad v2).
const (
	decimals      = 6
	unit          = int64(1000000) // base units per whole token
	totalSupply   = int64(1000000000)
	virtualGnot   = int64(30000000) // 30 GNOT virtual reserve (pricing only)
	virtualTokens = int64(1000000000)
	feeBps        = int64(100) // 1% trade fee (100 bps)
	minBuyIn      = int64(1000)
	maxTradeIn    = int64(1000000000) // 1,000 GNOT per buy / 1e9 whole tokens per sell
	maxInt64      = int64(9223372036854775807)
)

// registryPath is the Xanpad registry realm; trade events and the
// platform fee share go there.
const registryPath = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_registry_v2"

// symbol is this pool's token symbol, substituted per launch by the
// deployer.
const symbol = "KOMODO"

// tokenKey is the grc20reg lookup key of this pool's token realm,
// substituted per launch by the deployer. Tests override it with
// the test20 token key.
var tokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/xanpad_token_v2_komodo.KOMODO"

// creatorAddr is the token creator (from the launch request),
// substituted per launch by the deployer. Tests override it.
var creatorAddr address = address("g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r")

var (
	keeper       address
	poolGnot     int64 // real GNOT backing the curve (excludes accrued fees)
	tokenReserve int64 // whole tokens still in the curve pool
	creatorFees  int64 // accrued creator fees, ugnot (claimable)
	trades       int64
	volumeGnot   int64
	traders      map[address]bool
)

func init(cur realm) {
	keeper = cur.Previous().Address()
	tokenReserve = virtualTokens
	traders = make(map[address]bool)
	// Self-register as this symbol's trade pusher in the registry.
	// The registry must already be deployed and enabled (the
	// deployer deploys it first); in `gno test` it resolves from
	// the seeded module cache (deploy/seed-registry-modcache.sh).
	registry.RegisterPool(cross(cur), symbol)
}

// token resolves the GRC20 coin through the registry.
func token() *grc20.Token {
	return grc20reg.MustGet(tokenKey)
}

// tokenTeller is a teller bound to this realm's address: it moves
// tokens the pool itself owns, and pulls tokens users approved for
// the pool.
func tokenTeller(cur realm) grc20.Teller {
	return token().RealmTeller(0, cur)
}

// registryAddr is the Xanpad registry realm address, derived from
// its path, so fee forwarding needs no cross-realm call.
func registryAddr() address {
	return chain.PackageAddress(registryPath)
}

// getAmountOut prices a trade: constant product, fee-free curve.
// It panics on a non-positive input, an oversized input, an empty
// pool, or an intermediate product that would overflow int64.
func getAmountOut(amountIn, reserveIn, reserveOut int64) int64 {
	if amountIn <= 0 {
		panic("trade amount must be positive")
	}
	if amountIn > maxTradeIn {
		panic("trade amount too large")
	}
	if reserveIn <= 0 || reserveOut <= 0 {
		panic("pool is empty")
	}
	if amountIn > maxInt64/reserveOut {
		panic("trade too large for the pool")
	}
	return amountIn * reserveOut / (reserveIn + amountIn)
}

// priceMicroOf returns the price of one whole token in ugnot, scaled
// by 1e6 (initial price: 30000 = 0.03 ugnot/token).
func priceMicroOf(gnotReserve, tokenReserve int64) int64 {
	if tokenReserve <= 0 {
		return 0
	}
	if gnotReserve > maxInt64/1000000 {
		panic("price overflow")
	}
	return gnotReserve * 1000000 / tokenReserve
}

// sendGnot pays ugnot from the realm. Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// sendTokens pays whole tokens from the pool's own GRC20 balance.
// Zero sends are a no-op.
func sendTokens(cur realm, to address, whole int64) {
	if whole <= 0 {
		return
	}
	checkErr(tokenTeller(cur).Transfer(0, cur, to, whole*unit))
}

// pullTokens moves approved tokens from a user into the pool.
// whole is in whole tokens; the GRC20 amount is whole*unit.
func pullTokens(cur realm, from address, whole int64) {
	if whole <= 0 {
		panic("amount must be positive")
	}
	checkErr(tokenTeller(cur).TransferFrom(0, cur, from, cur.Address(), whole*unit))
}

// pushTrade reports a completed trade to the registry (live stats +
// trade feed). It is called after the pool state is updated, so the
// pushed price and reserves are the post-trade values.
func pushTrade(cur realm, side string, trader address, gnotAmount, tokenAmount, creatorFee, platformFee int64) {
	registry.RecordTrade(cross(cur), symbol, side, trader, gnotAmount, tokenAmount,
		priceMicroOf(virtualGnot+poolGnot, tokenReserve), creatorFee, platformFee,
		poolGnot, tokenReserve)
}

// Buy swaps sent GNOT for whole tokens at the curve price. minOut is
// slippage protection: the buy panics if it would return less.
// Returns the whole tokens received.
func Buy(cur realm, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Buy must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	amountIn := sent.AmountOf("ugnot")
	if amountIn < minBuyIn || amountIn > maxTradeIn {
		panic("buy between 1000 and 1000000000 ugnot (0.001-1000 GNOT)")
	}
	fee := amountIn * feeBps / 10000
	creatorFee := fee / 2
	platformFee := fee - creatorFee
	effectiveIn := amountIn - fee
	tokensOut := getAmountOut(effectiveIn, virtualGnot+poolGnot, tokenReserve)
	if tokensOut <= 0 {
		panic("buy returns no tokens")
	}
	if tokensOut < minOut {
		panic("slippage: output below minOut")
	}
	caller := cur.Previous().Address()
	poolGnot += effectiveIn
	tokenReserve -= tokensOut
	creatorFees += creatorFee
	trades++
	volumeGnot += amountIn
	traders[caller] = true
	sendTokens(cur, caller, tokensOut)
	sendGnot(cur, registryAddr(), platformFee)
	pushTrade(cur, "buy", caller, amountIn, tokensOut, creatorFee, platformFee)
	return tokensOut
}

// Sell swaps tokens back for GNOT at the curve price. amountIn is in
// GRC20 base units and must be a whole-token amount (divisible by
// 1,000,000); the caller must have approved the pool first. minOut
// is slippage protection: the sell panics if it would return less.
// Returns the net GNOT received (after the 1% fee).
func Sell(cur realm, amountIn, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Sell must be called directly by a user")
	}
	if amountIn <= 0 || amountIn%unit != 0 {
		panic("sell a whole-token amount (base units divisible by 1000000)")
	}
	wholeIn := amountIn / unit
	if wholeIn > maxTradeIn {
		panic("sell between 1 and 1000000000 whole tokens")
	}
	caller := cur.Previous().Address()
	grossOut := getAmountOut(wholeIn, tokenReserve, virtualGnot+poolGnot)
	fee := grossOut * feeBps / 10000
	creatorFee := fee / 2
	platformFee := fee - creatorFee
	netOut := grossOut - fee
	if netOut <= 0 {
		panic("sell returns no GNOT")
	}
	if netOut < minOut {
		panic("slippage: output below minOut")
	}
	if grossOut > poolGnot {
		panic("sell exceeds pool backing")
	}
	pullTokens(cur, caller, wholeIn)
	tokenReserve += wholeIn
	poolGnot -= grossOut
	creatorFees += creatorFee
	trades++
	volumeGnot += grossOut
	traders[caller] = true
	sendGnot(cur, caller, netOut)
	sendGnot(cur, registryAddr(), platformFee)
	pushTrade(cur, "sell", caller, grossOut, wholeIn, creatorFee, platformFee)
	return netOut
}

// ClaimCreatorFees pays the caller's accrued creator fees. Only the
// token creator can call it.
func ClaimCreatorFees(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("ClaimCreatorFees must be called directly by a user")
	}
	caller := cur.Previous().Address()
	if caller != creatorAddr {
		panic("only the token creator can claim creator fees")
	}
	amount := creatorFees
	if amount <= 0 {
		panic("no creator fees to claim")
	}
	creatorFees = 0
	sendGnot(cur, caller, amount)
	return amount
}

// Keeper returns the keeper address (the deployer).
func Keeper() address { return keeper }

// Creator returns the token creator address.
func Creator() address { return creatorAddr }

// Symbol returns this pool's token symbol.
func Symbol() string { return symbol }

// TokenKey returns the grc20reg key this pool trades.
func TokenKey() string { return tokenKey }

// PoolGnot returns the real GNOT backing the curve (ugnot).
func PoolGnot() int64 { return poolGnot }

// TokenReserve returns the whole tokens still in the curve pool.
func TokenReserve() int64 { return tokenReserve }

// CreatorFees returns the accrued, unclaimed creator fees (ugnot).
func CreatorFees() int64 { return creatorFees }

// Trades returns the number of trades through this pool.
func Trades() int64 { return trades }

// VolumeGnot returns the GNOT volume through this pool (ugnot).
func VolumeGnot() int64 { return volumeGnot }

// Price returns the current price of one whole token in ugnot,
// scaled by 1e6 (initial price: 30000 = 0.03 ugnot/token).
func Price() int64 { return priceMicroOf(virtualGnot+poolGnot, tokenReserve) }

// MarketCap returns the market cap in ugnot. It is defined exactly
// as the registry defines it (priceMicro * 1000, i.e. price per whole
// token x 1,000,000,000 whole tokens / 1,000,000), so the pool and the
// registry never disagree about a token's market cap.
func MarketCap() int64 {
	price := Price()
	if price > maxInt64/1000 {
		panic("market cap overflow")
	}
	return price * 1000
}

// QuoteBuy previews a buy: whole tokens received and fee (ugnot).
func QuoteBuy(amountIn int64) (tokensOut, fee int64) {
	if amountIn < minBuyIn || amountIn > maxTradeIn {
		panic("quote between 1000 and 1000000000 ugnot")
	}
	fee = amountIn * feeBps / 10000
	tokensOut = getAmountOut(amountIn-fee, virtualGnot+poolGnot, tokenReserve)
	return tokensOut, fee
}

// QuoteSell previews a sell: gross GNOT out, fee, and net GNOT out.
// amountIn is in GRC20 base units (floored to whole tokens).
func QuoteSell(amountIn int64) (grossOut, fee, netOut int64) {
	wholeIn := amountIn / unit
	if wholeIn <= 0 || wholeIn > maxTradeIn {
		panic("quote between 1 and 1000000000 whole tokens")
	}
	grossOut = getAmountOut(wholeIn, tokenReserve, virtualGnot+poolGnot)
	fee = grossOut * feeBps / 10000
	netOut = grossOut - fee
	return grossOut, fee, netOut
}

// PoolInfo returns the live curve state for the deployer script and
// debugging: (priceMicro, marketCap, poolGnot, tokenReserve, trades,
// volumeGnot, creatorFees).
func PoolInfo() (priceMicro, marketCap, poolGnotOut, tokenReserveOut, tradesOut, volumeGnotOut, creatorFeesOut int64) {
	return Price(), MarketCap(), poolGnot, tokenReserve, trades, volumeGnot, creatorFees
}

// TokenBalance returns the pool's own GRC20 balance in base units
// (the supply it holds for the curve).
func TokenBalance(cur realm) int64 { return token().BalanceOf(cur.Address()) }

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown — never user-supplied text.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Xanpad Pool — " + symbol + "\n\n")
	b.WriteString("Bonding-curve pool for a real GRC20 coin on Xanpad. Testnet play money only.\n\n")
	b.WriteString("Price: " + strconv.FormatInt(Price(), 10) + " micro-ugnot/whole token\n")
	b.WriteString("Market cap: " + strconv.FormatInt(MarketCap(), 10) + " ugnot\n")
	b.WriteString("Pool backing: " + strconv.FormatInt(poolGnot, 10) + " ugnot / " +
		strconv.FormatInt(tokenReserve, 10) + " whole tokens\n")
	b.WriteString("Trades: " + strconv.FormatInt(trades, 10) +
		" · Volume: " + strconv.FormatInt(volumeGnot, 10) + " ugnot\n")
	b.WriteString("Creator fees (unclaimed): " + strconv.FormatInt(creatorFees, 10) + " ugnot\n\n")
	b.WriteString("## Use it\n\n")
	b.WriteString("- `Buy(minOut)` with `-send <gnot>ugnot`\n")
	b.WriteString("- `Sell(amountInBase, minOut)` (approve the pool first; whole-token amounts only)\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
