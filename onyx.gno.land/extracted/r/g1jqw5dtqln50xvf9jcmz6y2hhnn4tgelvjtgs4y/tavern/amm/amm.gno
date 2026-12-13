// Package amm is the tavern market: constant-product (x*y=k) pools
// between any two GRC20 tokens registered in grc20reg, with a 30 bps
// swap fee that stays in the pool and accrues to liquidity providers.
//
// Reserves are stored fields, never read from token balances, so a
// donation to the realm address cannot move a price and the
// first-depositor share-inflation attack has nothing to inflate.
// Token movement goes through the grc20reg wrappers: users approve
// this realm's address as spender, and the realm draws on that
// allowance as itself (TransferFrom) or pays out of its own balance
// (Transfer).
package amm

import (
	"chain"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1jqw5dtqln50xvf9jcmz6y2hhnn4tgelvjtgs4y/tavernmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const pkgPath = "gno.land/r/g1jqw5dtqln50xvf9jcmz6y2hhnn4tgelvjtgs4y/tavern/amm"

var (
	pools       avl.Tree // poolID -> *pool
	lpBalances  avl.Tree // poolID + "|" + address -> int64 shares
	poolCounter int
)

type pool struct {
	id          int
	keyA, keyB  string // grc20reg keys, sorted: keyA < keyB
	reserveA    int64
	reserveB    int64
	totalShares int64
}

// RealmAddress is the address users approve as spender before the
// AMM can pull their tokens.
func RealmAddress() address { return chain.PackageAddress(pkgPath) }

// PoolCount returns how many pools exist.
func PoolCount() int { return pools.Size() }

// CreatePool opens a pool between two registered tokens and seeds it
// with the caller's liquidity. The caller must first approve
// RealmAddress() for both tokens. First LP shares equal amountA.
func CreatePool(cur realm, keyA, keyB string, amountA, amountB int64) int {
	if keyA == keyB {
		panic("amm: pool needs two different tokens")
	}
	if amountA <= 0 || amountB <= 0 {
		panic("amm: initial amounts must be positive")
	}
	checkDecimals(keyA)
	checkDecimals(keyB)
	ka, kb, amtA, amtB := sortPair(keyA, keyB, amountA, amountB)
	id := poolID(ka, kb)
	if pools.Has(id) {
		panic("amm: pool already exists for this pair")
	}
	caller := cur.Previous().Address()
	pull(cur, ka, caller, amtA)
	pull(cur, kb, caller, amtB)
	poolCounter++
	p := &pool{
		id:          poolCounter,
		keyA:        ka,
		keyB:        kb,
		reserveA:    amtA,
		reserveB:    amtB,
		totalShares: tavernmath.SharesForDeposit(amtA, amtB, 0, 0, 0),
	}
	pools.Set(id, p)
	setShares(id, caller, p.totalShares)
	chain.Emit("PoolCreated", "pool", id, "creator", string(caller),
		"amountA", strconv.FormatInt(amtA, 10), "amountB", strconv.FormatInt(amtB, 10))
	return p.id
}

// AddLiquidity deposits both tokens at the pool's current ratio.
// Only the proportional part of the offered amounts is pulled; the
// excess of the over-offered side stays in the caller's wallet.
// Returns the LP shares minted.
func AddLiquidity(cur realm, keyA, keyB string, amountA, amountB, minShares int64) int64 {
	if amountA <= 0 || amountB <= 0 {
		panic("amm: amounts must be positive")
	}
	ka, kb, amtA, amtB := sortPair(keyA, keyB, amountA, amountB)
	id := poolID(ka, kb)
	p := mustPool(id)

	// Size the deposit to the reserve ratio, Uniswap-v2 style.
	optimalB := tavernmath.Quote(amtA, p.reserveA, p.reserveB)
	useA, useB := amtA, amtB
	if optimalB <= amtB {
		useB = optimalB
	} else {
		useA = tavernmath.Quote(amtB, p.reserveB, p.reserveA)
	}
	if useA <= 0 || useB <= 0 {
		panic("amm: deposit too small for this pool ratio")
	}
	shares := tavernmath.SharesForDeposit(useA, useB, p.reserveA, p.reserveB, p.totalShares)
	if shares <= 0 {
		panic("amm: deposit mints zero shares")
	}
	if shares < minShares {
		panic("amm: shares below minShares")
	}
	caller := cur.Previous().Address()
	pull(cur, ka, caller, useA)
	pull(cur, kb, caller, useB)
	p.reserveA += useA
	p.reserveB += useB
	p.totalShares += shares
	setShares(id, caller, SharesOf(keyA, keyB, caller)+shares)
	chain.Emit("LiquidityAdded", "pool", id, "provider", string(caller),
		"amountA", strconv.FormatInt(useA, 10), "amountB", strconv.FormatInt(useB, 10),
		"shares", strconv.FormatInt(shares, 10))
	return shares
}

// RemoveLiquidity burns LP shares and pays out the proportional
// slice of both reserves, accumulated swap fees included.
func RemoveLiquidity(cur realm, keyA, keyB string, shares, minA, minB int64) (int64, int64) {
	ka, kb, _, _ := sortPair(keyA, keyB, 0, 0)
	flipped := ka != keyA
	id := poolID(ka, kb)
	p := mustPool(id)
	caller := cur.Previous().Address()
	owned := SharesOf(keyA, keyB, caller)
	if shares <= 0 || shares > owned {
		panic("amm: invalid shares to remove")
	}
	outA, outB := tavernmath.AmountsForShares(shares, p.reserveA, p.reserveB, p.totalShares)
	if outA < minA || outB < minB {
		panic("amm: payout below minimum")
	}
	// Effects before interactions.
	p.reserveA -= outA
	p.reserveB -= outB
	p.totalShares -= shares
	setShares(id, caller, owned-shares)
	if outA > 0 {
		grc20reg.Transfer(0, cur, ka, caller, outA)
	}
	if outB > 0 {
		grc20reg.Transfer(0, cur, kb, caller, outB)
	}
	chain.Emit("LiquidityRemoved", "pool", id, "provider", string(caller),
		"amountA", strconv.FormatInt(outA, 10), "amountB", strconv.FormatInt(outB, 10),
		"shares", strconv.FormatInt(shares, 10))
	if flipped {
		return outB, outA
	}
	return outA, outB
}

// Swap trades amountIn of tokenIn for tokenOut at the pool price,
// minus the 30 bps fee that stays in the pool. The caller must
// first approve RealmAddress() for tokenIn. Returns amountOut.
func Swap(cur realm, keyIn, keyOut string, amountIn, minOut int64) int64 {
	if amountIn <= 0 {
		panic("amm: amountIn must be positive")
	}
	ka, kb, _, _ := sortPair(keyIn, keyOut, 0, 0)
	inIsA := ka == keyIn
	id := poolID(ka, kb)
	p := mustPool(id)

	reserveIn, reserveOut := p.reserveB, p.reserveA
	if inIsA {
		reserveIn, reserveOut = p.reserveA, p.reserveB
	}
	amountOut := tavernmath.GetAmountOut(amountIn, reserveIn, reserveOut)
	if amountOut <= 0 {
		panic("amm: swap output is zero")
	}
	if amountOut < minOut {
		panic("amm: output below minOut")
	}
	caller := cur.Previous().Address()
	// Effects before interactions: full amountIn (fee included)
	// enters the input reserve.
	if inIsA {
		p.reserveA += amountIn
		p.reserveB -= amountOut
	} else {
		p.reserveB += amountIn
		p.reserveA -= amountOut
	}
	pull(cur, keyIn, caller, amountIn)
	grc20reg.Transfer(0, cur, keyOut, caller, amountOut)
	chain.Emit("Swap", "pool", id, "trader", string(caller),
		"tokenIn", keyIn, "amountIn", strconv.FormatInt(amountIn, 10),
		"tokenOut", keyOut, "amountOut", strconv.FormatInt(amountOut, 10))
	return amountOut
}

// QuoteOut previews a swap without executing it.
func QuoteOut(keyIn, keyOut string, amountIn int64) int64 {
	ka, kb, _, _ := sortPair(keyIn, keyOut, 0, 0)
	p := mustPool(poolID(ka, kb))
	if ka == keyIn {
		return tavernmath.GetAmountOut(amountIn, p.reserveA, p.reserveB)
	}
	return tavernmath.GetAmountOut(amountIn, p.reserveB, p.reserveA)
}

// Reserves returns the stored reserves in the caller's key order.
func Reserves(keyA, keyB string) (int64, int64) {
	ka, kb, _, _ := sortPair(keyA, keyB, 0, 0)
	p := mustPool(poolID(ka, kb))
	if ka == keyA {
		return p.reserveA, p.reserveB
	}
	return p.reserveB, p.reserveA
}

// TotalShares returns a pool's total LP shares.
func TotalShares(keyA, keyB string) int64 {
	ka, kb, _, _ := sortPair(keyA, keyB, 0, 0)
	return mustPool(poolID(ka, kb)).totalShares
}

// SharesOf returns owner's LP shares in a pool (0 if none).
func SharesOf(keyA, keyB string, owner address) int64 {
	ka, kb, _, _ := sortPair(keyA, keyB, 0, 0)
	v := lpBalances.Get(poolID(ka, kb) + "|" + string(owner))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Render is the realm's public gnoweb page: every pool, its
// reserves and spot price.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern AMM\n\n")
	b.WriteString("Constant-product pools, 30 bps fee to LPs. ")
	b.WriteString("Approve `" + string(RealmAddress()) + "` as spender, then CreatePool / AddLiquidity / Swap.\n\n")
	b.WriteString("Pools: " + strconv.Itoa(pools.Size()) + "\n\n")
	pools.Iterate("", "", func(key string, value any) bool {
		p := value.(*pool)
		b.WriteString("## Pool #" + strconv.Itoa(p.id) + "\n\n")
		b.WriteString("- A `" + p.keyA + "` reserve " + strconv.FormatInt(p.reserveA, 10) + "\n")
		b.WriteString("- B `" + p.keyB + "` reserve " + strconv.FormatInt(p.reserveB, 10) + "\n")
		b.WriteString("- LP shares " + strconv.FormatInt(p.totalShares, 10) + "\n")
		if p.reserveA > 0 {
			b.WriteString("- Spot B per A (x1e6): " +
				strconv.FormatInt(tavernmath.SpotPriceScaled(p.reserveA, p.reserveB, 1_000_000), 10) + "\n")
		}
		b.WriteString("\n")
		return false
	})
	return b.String()
}

func poolID(ka, kb string) string { return ka + "|" + kb }

// sortPair orders the two keys (and their amounts) so a pair has one
// canonical pool regardless of argument order.
func sortPair(keyA, keyB string, amountA, amountB int64) (string, string, int64, int64) {
	keys := []string{keyA, keyB}
	sort.Strings(keys)
	if keys[0] == keyA {
		return keyA, keyB, amountA, amountB
	}
	return keyB, keyA, amountB, amountA
}

func mustPool(id string) *pool {
	v := pools.Get(id)
	if v == nil {
		panic("amm: pool does not exist for this pair")
	}
	return v.(*pool)
}

func setShares(id string, owner address, shares int64) {
	k := id + "|" + string(owner)
	if shares == 0 {
		lpBalances.Remove(k)
		return
	}
	lpBalances.Set(k, shares)
}

// pull draws amount of a token from `from` on the allowance they
// granted this realm.
func pull(cur realm, key string, from address, amount int64) {
	grc20reg.TransferFrom(0, cur, key, from, RealmAddress(), amount)
}

func checkDecimals(key string) {
	token := grc20reg.MustGet(key)
	if token.GetDecimals() > tavernmath.MaxDecimals {
		panic("amm: token decimals above 9 not supported")
	}
}
