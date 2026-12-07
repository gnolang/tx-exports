// Package astroswap is a GnoSwap-style AMM DEX Router + Liquidity Pool + GRC-721 LP
// Position NFT realm on Gno.land Onyx testnet (onyx-1), natively integrated with AstroLock.
//
// Features:
//   - CreatePool & AddLiquidity for any GRC-20 pair registered in r/nt/grc20reg/v0
//     (e.g. wugnot + ASTRO) -> mints a GRC-721 Position NFT (p/nt/grc721/v0).
//   - SwapExactIn constant-product AMM router with configurable LP swap fee (default 0.3%).
//   - Real-time fee-per-liquidity accounting (128-bit overflow-safe math/bits).
//   - RemoveLiquidity burns an unlocked LP Position NFT and returns reserves + fees.
//   - Implements astrolock_types.PositionAdapter so LP Position NFTs can be time-locked
//     in AstroLock while still harvesting REAL swap fees via astrolock.CollectLPFees!
package astroswap

import (
	"chain"
	"math/bits"
	"math/overflow"
	"strconv"
	"strings"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	AdapterID     = "astroswap"
	LockerPkgPath = "gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock"
	FeePrecision  = uint64(1_000_000_000_000) // 1e12 accumulator scale
)

type Pool struct {
	Key            string // token0Key:token1Key:feeBps
	Token0Key      string
	Token1Key      string
	Token0Symbol   string
	Token1Symbol   string
	Token0Decimals int
	Token1Decimals int
	FeeBps         int64 // e.g. 30 = 0.30%
	Reserve0       int64
	Reserve1       int64
	TotalLiquidity int64
	AccFee0PerLiq  uint64 // scaled by FeePrecision
	AccFee1PerLiq  uint64 // scaled by FeePrecision
	TotalFees0     int64
	TotalFees1     int64
	SwapCount      uint64
}

type Position struct {
	ID            string
	PoolKey       string
	TickLower     int64
	TickUpper     int64
	Liquidity     int64
	FeeDebt0      uint64
	FeeDebt1      uint64
	Owed0         int64
	Owed1         int64
	Burned        bool
}

type astroSwapAdapter struct{}

var (
	nftToken      *grc721.Token
	nftLedger     *grc721.PrivateLedger
	nftTeller     grc721.Teller
	pools         avl.Tree // poolKey -> *Pool
	positions     avl.Tree // tokenID -> *Position
	nextPosID     uint64
	vaultAddr     address
	lockerAddr    address
	pkgPath       string
	adapterSingle = &astroSwapAdapter{}
)

func init(cur realm) {
	pkgPath = cur.PkgPath()
	vaultAddr = cur.Address()
	lockerAddr = chain.PackageAddress(LockerPkgPath)

	nftToken, nftLedger = grc721.NewToken("AstroSwap LP Position", "ASLP", seqid.ID(0), cur)
	nftTeller = nftLedger.CallerTeller()

	// Propose adapter to AstroLock (admin activates via astrolock.ApproveAdapter(cross, "astroswap"))
	astrolock.ProposeAdapter(cross(cur), AdapterID, adapterSingle)
}

func GetVaultAddress() string {
	return vaultAddr.String()
}

// -----------------------------------------------------------------------------
// DEX Pool, Liquidity & Swap Router Entrypoints
// -----------------------------------------------------------------------------

func poolKeyFor(token0Key, token1Key string, feeBps int64) string {
	return token0Key + ":" + token1Key + ":" + strconv.FormatInt(feeBps, 10)
}

// CreatePool initializes a liquidity pool for two grc20reg/v0 tokens.
func CreatePool(_ realm, token0Key string, token1Key string, feeBps int64) string {
	return createPoolInternal(token0Key, token1Key, feeBps)
}

func createPoolInternal(token0Key string, token1Key string, feeBps int64) string {
	require(token0Key != "" && token1Key != "" && token0Key != token1Key, "invalid token pair")
	require(feeBps >= 5 && feeBps <= 1000, "feeBps must be between 5 (0.05%) and 1000 (10%)")

	t0 := grc20reg.MustGet(token0Key)
	t1 := grc20reg.MustGet(token1Key)

	key := poolKeyFor(token0Key, token1Key, feeBps)
	require(!pools.Has(key), "pool already exists: "+key)

	p := &Pool{
		Key:            key,
		Token0Key:      token0Key,
		Token1Key:      token1Key,
		Token0Symbol:   t0.GetSymbol(),
		Token1Symbol:   t1.GetSymbol(),
		Token0Decimals: t0.GetDecimals(),
		Token1Decimals: t1.GetDecimals(),
		FeeBps:         feeBps,
	}
	pools.Set(key, p)

	chain.Emit("AstroSwapPoolCreated", "poolKey", key, "token0", token0Key, "token1", token1Key, "feeBps", strconv.FormatInt(feeBps, 10))
	return key
}

// AddLiquidity deposits token0 & token1 into the pool (auto-creating the pool if needed)
// and mints a GRC-721 LP Position NFT representing the provider's share.
// Prerequisites: caller must Approve(vaultAddr, amount) on both token0 and token1.
func AddLiquidity(
	cur realm,
	token0Key string,
	token1Key string,
	feeBps int64,
	amount0 int64,
	amount1 int64,
	tickLower int64,
	tickUpper int64,
) string {
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(amount0 > 0 && amount1 > 0, "amounts must be positive")
	require(tickLower < tickUpper, "tickLower must be < tickUpper")
	if feeBps == 0 {
		feeBps = 30 // 0.30% default
	}

	key := poolKeyFor(token0Key, token1Key, feeBps)
	if !pools.Has(key) {
		createPoolInternal(token0Key, token1Key, feeBps)
	}
	p := mustGetPool(key)

	t0 := grc20reg.MustGet(p.Token0Key)
	t1 := grc20reg.MustGet(p.Token1Key)

	// Pull real GRC-20 tokens into DEX escrow via canonical RealmTeller
	teller0 := t0.RealmTeller(0, cur)
	teller1 := t1.RealmTeller(0, cur)
	require(t0.Allowance(caller, vaultAddr) >= amount0, "insufficient token0 allowance for AstroSwap")
	require(t1.Allowance(caller, vaultAddr) >= amount1, "insufficient token1 allowance for AstroSwap")

	checkErr(teller0.TransferFrom(0, cur, caller, vaultAddr, amount0))
	checkErr(teller1.TransferFrom(0, cur, caller, vaultAddr, amount1))

	// Calculate minted liquidity units
	var liq int64
	if p.TotalLiquidity == 0 {
		liq = isqrtMul(amount0, amount1)
		require(liq > 0, "initial liquidity too small")
	} else {
		l0 := mulDiv64(amount0, p.TotalLiquidity, p.Reserve0)
		l1 := mulDiv64(amount1, p.TotalLiquidity, p.Reserve1)
		if l0 < l1 {
			liq = l0
		} else {
			liq = l1
		}
		require(liq > 0, "minted liquidity must be positive")
	}

	p.Reserve0 = overflow.Add64p(p.Reserve0, amount0)
	p.Reserve1 = overflow.Add64p(p.Reserve1, amount1)
	p.TotalLiquidity = overflow.Add64p(p.TotalLiquidity, liq)

	// Mint GRC-721 LP Position NFT to caller
	nextPosID++
	tid := strconv.FormatUint(nextPosID, 10)
	checkErr(nftLedger.Mint(caller, grc721.TokenID(tid)))

	pos := &Position{
		ID:        tid,
		PoolKey:   key,
		TickLower: tickLower,
		TickUpper: tickUpper,
		Liquidity: liq,
		FeeDebt0:  p.AccFee0PerLiq,
		FeeDebt1:  p.AccFee1PerLiq,
	}
	positions.Set(tid, pos)

	chain.Emit(
		"AstroSwapAddLiquidity",
		"tokenId", tid,
		"poolKey", key,
		"provider", caller.String(),
		"amount0", strconv.FormatInt(amount0, 10),
		"amount1", strconv.FormatInt(amount1, 10),
		"liquidity", strconv.FormatInt(liq, 10),
	)

	return tid
}

// SwapExactIn swaps `amountIn` of token0->token1 (zeroForOne=true) or token1->token0 (false),
// deducting `FeeBps` into the pool's LP fee accumulator for all LP Position NFT holders (including locked ones!).
func SwapExactIn(
	cur realm,
	poolKey string,
	zeroForOne bool,
	amountIn int64,
	minAmountOut int64,
) int64 {
	caller := cur.Previous().Address()
	require(caller.IsValid(), "invalid caller")
	require(amountIn > 0, "amountIn must be positive")

	p := mustGetPool(poolKey)
	require(p.TotalLiquidity > 0 && p.Reserve0 > 0 && p.Reserve1 > 0, "pool has no liquidity")

	fee := mulDiv64(amountIn, p.FeeBps, 10000)
	if fee == 0 && p.FeeBps > 0 {
		fee = 1
	}
	amountInNet := overflow.Sub64p(amountIn, fee)
	require(amountInNet > 0, "amountIn too small after fee")

	t0 := grc20reg.MustGet(p.Token0Key)
	t1 := grc20reg.MustGet(p.Token1Key)
	teller0 := t0.RealmTeller(0, cur)
	teller1 := t1.RealmTeller(0, cur)

	var amountOut int64
	if zeroForOne {
		// token0 in -> token1 out: amountOut = (reserve1 * amountInNet) / (reserve0 + amountInNet)
		denom := overflow.Add64p(p.Reserve0, amountInNet)
		amountOut = mulDiv64(p.Reserve1, amountInNet, denom)
		require(amountOut > 0 && amountOut >= minAmountOut, "slippage or zero output")
		require(amountOut < p.Reserve1, "insufficient reserve1")

		require(t0.Allowance(caller, vaultAddr) >= amountIn, "insufficient token0 allowance")
		checkErr(teller0.TransferFrom(0, cur, caller, vaultAddr, amountIn))

		p.Reserve0 = overflow.Add64p(p.Reserve0, amountInNet)
		p.Reserve1 = overflow.Sub64p(p.Reserve1, amountOut)
		p.TotalFees0 = overflow.Add64p(p.TotalFees0, fee)
		p.AccFee0PerLiq += mulDivU64(uint64(fee), FeePrecision, uint64(p.TotalLiquidity))

		checkErr(teller1.Transfer(0, cur, caller, amountOut))
	} else {
		// token1 in -> token0 out
		denom := overflow.Add64p(p.Reserve1, amountInNet)
		amountOut = mulDiv64(p.Reserve0, amountInNet, denom)
		require(amountOut > 0 && amountOut >= minAmountOut, "slippage or zero output")
		require(amountOut < p.Reserve0, "insufficient reserve0")

		require(t1.Allowance(caller, vaultAddr) >= amountIn, "insufficient token1 allowance")
		checkErr(teller1.TransferFrom(0, cur, caller, vaultAddr, amountIn))

		p.Reserve1 = overflow.Add64p(p.Reserve1, amountInNet)
		p.Reserve0 = overflow.Sub64p(p.Reserve0, amountOut)
		p.TotalFees1 = overflow.Add64p(p.TotalFees1, fee)
		p.AccFee1PerLiq += mulDivU64(uint64(fee), FeePrecision, uint64(p.TotalLiquidity))

		checkErr(teller0.Transfer(0, cur, caller, amountOut))
	}

	p.SwapCount++
	chain.Emit(
		"AstroSwapExecuted",
		"poolKey", poolKey,
		"trader", caller.String(),
		"zeroForOne", strconv.FormatBool(zeroForOne),
		"amountIn", strconv.FormatInt(amountIn, 10),
		"amountOut", strconv.FormatInt(amountOut, 10),
		"fee", strconv.FormatInt(fee, 10),
	)
	return amountOut
}

// CollectFee lets the direct owner of an unlocked LP Position NFT harvest its accrued swap fees.
func CollectFee(cur realm, tokenID string) string {
	caller := cur.Previous().Address()
	owner, err := nftToken.OwnerOf(grc721.TokenID(tokenID))
	checkErr(err)
	require(owner == caller, "unauthorized: caller is not position NFT owner")
	return collectPositionFees(cur, tokenID, caller)
}

// RemoveLiquidity burns an unlocked LP Position NFT and returns underlying reserves + accrued fees.
func RemoveLiquidity(cur realm, tokenID string) (int64, int64) {
	caller := cur.Previous().Address()
	owner, err := nftToken.OwnerOf(grc721.TokenID(tokenID))
	checkErr(err)
	require(owner == caller, "unauthorized: caller is not position NFT owner (unlock from AstroLock first)")

	pos := mustGetPosition(tokenID)
	require(!pos.Burned, "position already burned")
	p := mustGetPool(pos.PoolKey)

	// Settle accrued fees first
	collectPositionFees(cur, tokenID, caller)

	out0 := mulDiv64(p.Reserve0, pos.Liquidity, p.TotalLiquidity)
	out1 := mulDiv64(p.Reserve1, pos.Liquidity, p.TotalLiquidity)

	p.Reserve0 = overflow.Sub64p(p.Reserve0, out0)
	p.Reserve1 = overflow.Sub64p(p.Reserve1, out1)
	p.TotalLiquidity = overflow.Sub64p(p.TotalLiquidity, pos.Liquidity)
	pos.Liquidity = 0
	pos.Burned = true

	checkErr(nftLedger.Burn(grc721.TokenID(tokenID)))

	if out0 > 0 {
		t0 := grc20reg.MustGet(p.Token0Key)
		checkErr(t0.RealmTeller(0, cur).Transfer(0, cur, caller, out0))
	}
	if out1 > 0 {
		t1 := grc20reg.MustGet(p.Token1Key)
		checkErr(t1.RealmTeller(0, cur).Transfer(0, cur, caller, out1))
	}

	chain.Emit("AstroSwapRemoveLiquidity", "tokenId", tokenID, "owner", caller.String(), "out0", strconv.FormatInt(out0, 10), "out1", strconv.FormatInt(out1, 10))
	return out0, out1
}

// -----------------------------------------------------------------------------
// GRC-721 Public Wrapper Surface
// -----------------------------------------------------------------------------

func Approve(cur realm, to address, tokenID string) {
	checkErr(nftTeller.Approve(0, cur, to, grc721.TokenID(tokenID)))
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	checkErr(nftTeller.SetApprovalForAll(0, cur, operator, approved))
}

func TransferFrom(cur realm, from, to address, tokenID string) {
	checkErr(nftTeller.TransferFrom(0, cur, from, to, grc721.TokenID(tokenID)))
}

func OwnerOf(tokenID string) string {
	owner, err := nftToken.OwnerOf(grc721.TokenID(tokenID))
	if err != nil {
		return ""
	}
	return owner.String()
}

// -----------------------------------------------------------------------------
// AstroLock PositionAdapter Implementation
// -----------------------------------------------------------------------------

func (a *astroSwapAdapter) DEXName() string        { return "AstroSwap DEX (Onyx)" }
func (a *astroSwapAdapter) CollectionPath() string { return pkgPath }
func (a *astroSwapAdapter) VaultAddress() address  { return vaultAddr }

func (a *astroSwapAdapter) OwnerOf(tokenID string) (address, error) {
	return nftToken.OwnerOf(grc721.TokenID(tokenID))
}

func (a *astroSwapAdapter) TransferIn(cur realm, from address, tokenID string) error {
	require(cur.Previous().Address() == lockerAddr, "unauthorized: only AstroLock locker realm can call TransferIn")
	return nftLedger.TransferFrom(vaultAddr, from, vaultAddr, grc721.TokenID(tokenID))
}

func (a *astroSwapAdapter) TransferOut(cur realm, to address, tokenID string) error {
	require(cur.Previous().Address() == lockerAddr, "unauthorized: only AstroLock locker realm can call TransferOut")
	return nftLedger.TransferFrom(vaultAddr, vaultAddr, to, grc721.TokenID(tokenID))
}

func (a *astroSwapAdapter) CollectFees(cur realm, tokenID string, recipient address) (string, error) {
	require(cur.Previous().Address() == lockerAddr, "unauthorized: only AstroLock locker realm can call CollectFees")
	summary := collectPositionFees(cur, tokenID, recipient)
	return summary, nil
}

func (a *astroSwapAdapter) PositionInfo(tokenID string) types.PositionMeta {
	val := positions.Get(tokenID)
	if val == nil {
		return types.PositionMeta{DEXName: a.DEXName()}
	}
	pos := val.(*Position)
	p := mustGetPool(pos.PoolKey)
	u0, u1 := pendingFees(pos, p)
	feeTier := formatFeeBps(p.FeeBps)
	return types.PositionMeta{
		DEXName:    a.DEXName(),
		PoolName:   p.Token0Symbol + " / " + p.Token1Symbol + " (" + feeTier + ")",
		PoolKey:    p.Key,
		Token0:     p.Token0Symbol,
		Token1:     p.Token1Symbol,
		FeeTier:    feeTier,
		TickLower:  pos.TickLower,
		TickUpper:  pos.TickUpper,
		Liquidity:  strconv.FormatInt(pos.Liquidity, 10),
		Unclaimed0: ufmt.Sprintf("%d %s", u0, p.Token0Symbol),
		Unclaimed1: ufmt.Sprintf("%d %s", u1, p.Token1Symbol),
	}
}

func collectPositionFees(cur realm, tokenID string, recipient address) string {
	pos := mustGetPosition(tokenID)
	p := mustGetPool(pos.PoolKey)
	u0, u1 := pendingFees(pos, p)
	pos.FeeDebt0 = p.AccFee0PerLiq
	pos.FeeDebt1 = p.AccFee1PerLiq
	pos.Owed0 = 0
	pos.Owed1 = 0

	if u0 > 0 {
		t0 := grc20reg.MustGet(p.Token0Key)
		checkErr(t0.RealmTeller(0, cur).Transfer(0, cur, recipient, u0))
	}
	if u1 > 0 {
		t1 := grc20reg.MustGet(p.Token1Key)
		checkErr(t1.RealmTeller(0, cur).Transfer(0, cur, recipient, u1))
	}

	return ufmt.Sprintf("%d %s + %d %s", u0, p.Token0Symbol, u1, p.Token1Symbol)
}

func pendingFees(pos *Position, p *Pool) (int64, int64) {
	var f0, f1 int64
	if pos.Liquidity > 0 {
		if p.AccFee0PerLiq > pos.FeeDebt0 {
			delta0 := p.AccFee0PerLiq - pos.FeeDebt0
			f0 = int64(mulDivU64(uint64(pos.Liquidity), delta0, FeePrecision))
		}
		if p.AccFee1PerLiq > pos.FeeDebt1 {
			delta1 := p.AccFee1PerLiq - pos.FeeDebt1
			f1 = int64(mulDivU64(uint64(pos.Liquidity), delta1, FeePrecision))
		}
	}
	return overflow.Add64p(pos.Owed0, f0), overflow.Add64p(pos.Owed1, f1)
}

// -----------------------------------------------------------------------------
// Frontend Discovery JSON Queries & GnoWeb Render
// -----------------------------------------------------------------------------

func GetPoolsJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	pools.Iterate("", "", func(_ string, val any) bool {
		p := val.(*Pool)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(
			`{"key":"%s","token0Key":"%s","token1Key":"%s","token0Symbol":"%s","token1Symbol":"%s","feeBps":%d,"reserve0":"%d","reserve1":"%d","totalLiquidity":"%d","totalFees0":"%d","totalFees1":"%d","swapCount":%d}`,
			types.EscapeJSON(p.Key),
			types.EscapeJSON(p.Token0Key),
			types.EscapeJSON(p.Token1Key),
			types.EscapeJSON(p.Token0Symbol),
			types.EscapeJSON(p.Token1Symbol),
			p.FeeBps,
			p.Reserve0,
			p.Reserve1,
			p.TotalLiquidity,
			p.TotalFees0,
			p.TotalFees1,
			p.SwapCount,
		))
		return false
	})
	b.WriteString("]")
	return b.String()
}

func GetUserPositionsJSON(ownerAddr string) string {
	target := address(ownerAddr)
	var b strings.Builder
	b.WriteString("[")
	first := true
	positions.Iterate("", "", func(key string, val any) bool {
		pos := val.(*Position)
		if pos.Burned {
			return false
		}
		owner, err := nftToken.OwnerOf(grc721.TokenID(key))
		if err != nil || owner != target {
			return false
		}
		p := mustGetPool(pos.PoolKey)
		u0, u1 := pendingFees(pos, p)
		feeTier := formatFeeBps(p.FeeBps)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(
			`{"tokenId":"%s","poolName":"%s / %s (%s)","poolKey":"%s","token0":"%s","token1":"%s","feeTier":"%s","tickLower":%d,"tickUpper":%d,"liquidity":"%d","unclaimed0":"%d %s","unclaimed1":"%d %s"}`,
			types.EscapeJSON(pos.ID),
			types.EscapeJSON(p.Token0Symbol), types.EscapeJSON(p.Token1Symbol), feeTier,
			types.EscapeJSON(p.Key),
			types.EscapeJSON(p.Token0Symbol), types.EscapeJSON(p.Token1Symbol), feeTier,
			pos.TickLower, pos.TickUpper, pos.Liquidity,
			u0, types.EscapeJSON(p.Token0Symbol),
			u1, types.EscapeJSON(p.Token1Symbol),
		))
		return false
	})
	b.WriteString("]")
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# AstroSwap AMM DEX Router (Onyx Testnet)\n\n")
	b.WriteString(ufmt.Sprintf("- **Router / Escrow Vault Address:** `%s`\n", vaultAddr.String()))
	b.WriteString(ufmt.Sprintf("- **Active Pools:** `%d` • **LP Position NFTs Minted:** `%d`\n\n", pools.Size(), nextPosID))
	if pools.Size() > 0 {
		b.WriteString("| Pool Key | Reserves | Total Liquidity | Swaps | Fees Earned |\n|---|---|---|---|---|\n")
		pools.Iterate("", "", func(_ string, val any) bool {
			p := val.(*Pool)
			b.WriteString(ufmt.Sprintf("| `%s` | `%d %s` / `%d %s` | `%d` | `%d` | `%d %s` + `%d %s` |\n",
				p.Key, p.Reserve0, p.Token0Symbol, p.Reserve1, p.Token1Symbol, p.TotalLiquidity, p.SwapCount,
				p.TotalFees0, p.Token0Symbol, p.TotalFees1, p.Token1Symbol))
			return false
		})
	}
	return b.String()
}

// -----------------------------------------------------------------------------
// Math & Internal Helpers
// -----------------------------------------------------------------------------

func mustGetPool(key string) *Pool {
	val := pools.Get(key)
	require(val != nil, "pool not found: "+key)
	return val.(*Pool)
}

func mustGetPosition(tid string) *Position {
	val := positions.Get(tid)
	require(val != nil, "position not found: "+tid)
	return val.(*Position)
}

func formatFeeBps(bps int64) string {
	whole := bps / 100
	frac := bps % 100
	if frac == 0 {
		return ufmt.Sprintf("%d%%", whole)
	}
	if frac%10 == 0 {
		return ufmt.Sprintf("%d.%d%%", whole, frac/10)
	}
	return ufmt.Sprintf("%d.%02d%%", whole, frac)
}

func mulDiv64(a, b, d int64) int64 {
	return int64(mulDivU64(uint64(a), uint64(b), uint64(d)))
}

func mulDivU64(a, b, d uint64) uint64 {
	hi, lo := bits.Mul64(a, b)
	q, _ := bits.Div64(hi, lo, d)
	return q
}

func isqrtMul(a, b int64) int64 {
	// Integer square root of a*b via Newton iteration (safe for typical reserves up to 1e18)
	ua, ub := uint64(a), uint64(b)
	hi, lo := bits.Mul64(ua, ub)
	if hi == 0 {
		return int64(isqrt64(lo))
	}
	// Approximate using sqrt(a) * sqrt(b) when product exceeds uint64
	return int64(isqrt64(ua) * isqrt64(ub))
}

func isqrt64(n uint64) uint64 {
	if n < 2 {
		return n
	}
	x := n
	y := (x + 1) >> 1
	for y < x {
		x = y
		y = (x + n/x) >> 1
	}
	return x
}

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
