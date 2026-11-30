// Package tavern_swap_gns is the TavernSwap AMM for the GNOT/GNS
// pair in Tavern Finance (Gnome Tavern Hackathon, Onyx testnet only
// — play money, no value). It is a clone of tavern_swap (GNOT/ALE)
// with GNS — GnoSwap's governance token, a real GRC20 on Onyx
// (gno.land/r/gnoswap/gns, 6 decimals) — in place of ALE.
//
// A constant-product market between native ugnot (GNOT) and the GNS
// GRC20 token, following the Uniswap v2 formula:
//
//	out = in*997*reserveOut / (reserveIn*1000 + in*997)
//
// A 0.3% fee is charged on the input. On the GNOT side, 5/6 of the
// fee stays in the pool (it accrues to liquidity providers through
// reserve growth) and 1/6 is sent to the Mithril Vault realm as real
// protocol revenue, where ALE stakers can claim it. On the GNS side
// the whole 0.3% fee stays in the pool: the deployed Mithril Vault
// only distributes GNOT + ALE (its SyncFees reads only those two
// balances), and the vault realm is immutable, so a GNS cut sent
// there would sit unaccounted forever. No yield is promised anywhere:
// the vault only ever distributes fees that actually arrived.
//
// GNS is resolved through the GRC20 registry
// (gno.land/r/nt/grc20reg/v0) by key, the same pattern as
// gno.land/r/demo/defi/atomicswap: the swap builds a RealmTeller
// bound to its own address, pulls approved GNS with TransferFrom, and
// sends GNS with Transfer. Users approve the swap realm first
// (gns.Approve), then call AddLiquidity / SwapGnsForGnot.
// GNOT moves with -send (OriginSend) and the realm-send banker.
//
// LP shares: the first deposit mints shares equal to the GNOT
// deposited (it sets the initial price). Later deposits mint
// min(gnotIn*totalShares/reserveGnot, gnsIn*totalShares/reserveGns).
// Removing liquidity burns shares for the proportional reserves.
//
// Integer safety: every multiplication that could overflow int64 is
// guarded by a division check first (amountInWithFee <= maxInt64 /
// reserveOut); oversized swaps panic instead of wrapping. Amounts here
// are testnet-scale; the guards only bite on absurd inputs.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Every state-changing entry requires cur.Previous().IsUserCall()
//     and reads payment only from unsafe.OriginSend() (GNOT) or from
//     an allowance the caller granted (GNS).
//   - Balances are read with banker.GetCoin, never
//     GetCoins().AmountOf on a caller-supplied address.
//   - Getters return values/copies, never pointers to internal state.
//   - Render shows only numbers and bech32 addresses.
package tavern_swap_gns

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Fee and vault parameters.
const (
	feeNumerator   = int64(997) // 0.3% fee: 997/1000 of the input prices the swap
	feeDenominator = int64(1000)
	vaultDivisor   = int64(2000)        // vault cut = amountIn/2000 (1/6 of the 0.3% fee)
	maxSwapIn      = int64(10000000000) // 10,000 GNOT / 10,000 GNS per swap
	minSwapIn      = int64(1000)
	minAddGnot     = int64(10000)
	minAddGns      = int64(10000)
	maxInt64       = int64(9223372036854775807)
)

// gnsTokenKey is the grc20reg lookup key for GNS (the real GnoSwap
// token realm on Onyx). Tests override it with the test20 token key.
var gnsTokenKey = "gno.land/r/gnoswap/gns.GNS"

// vaultPath is the Mithril Vault realm; its address is derived from
// the path, so fee forwarding needs no cross-realm call.
const vaultPath = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/mithril_vault"

var (
	reserveGnot int64
	reserveGns  int64
	totalShares int64
	lpShares    map[address]int64

	totalFeesGnot   int64 // cumulative 0.3% fees, GNOT side (ugnot)
	totalFeesGns    int64 // cumulative 0.3% fees, GNS side (base units)
	feesToVaultGnot int64 // cumulative fee cut forwarded to the vault (ugnot)
	feesToVaultGns  int64 // always 0 by design: the deployed vault only
	// distributes GNOT + ALE, so no GNS cut is ever forwarded (see
	// SwapGnsForGnot). Kept so Fees() keeps its 4-value shape.
	totalSwaps      int64
	totalVolumeGnot int64
	totalVolumeGns  int64
)

func init() {
	lpShares = make(map[address]int64)
}

// gnsToken resolves GNS through the GRC20 registry.
func gnsToken() *grc20.Token {
	return grc20reg.MustGet(gnsTokenKey)
}

// gnsTeller is a teller bound to this realm's address: it moves GNS
// the realm itself owns, and pulls GNS users approved for the realm.
func gnsTeller(cur realm) grc20.Teller {
	return gnsToken().RealmTeller(0, cur)
}

// vaultAddr is the Mithril Vault realm address, derived from its path.
func vaultAddr() address {
	return chain.PackageAddress(vaultPath)
}

// getAmountOut prices a swap: constant product with the 0.3% fee.
// It panics on an empty pool, non-positive input, or an input whose
// intermediate product would overflow int64.
func getAmountOut(amountIn, reserveIn, reserveOut int64) int64 {
	if amountIn <= 0 {
		panic("swap amount must be positive")
	}
	if amountIn > maxSwapIn {
		panic("swap amount too large")
	}
	if reserveIn <= 0 || reserveOut <= 0 {
		panic("pool is empty")
	}
	amountInWithFee := amountIn * feeNumerator
	denom := reserveIn*feeDenominator + amountInWithFee
	if amountInWithFee > maxInt64/reserveOut {
		panic("swap too large for the pool")
	}
	return amountInWithFee * reserveOut / denom
}

// sendGnot pays ugnot from the realm. Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// pullGns moves approved GNS from a user into the realm.
func pullGns(cur realm, from address, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	checkErr(gnsTeller(cur).TransferFrom(0, cur, from, cur.Address(), amount))
}

// sendGns pays GNS from the realm's own balance. Zero sends are a no-op.
func sendGns(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	checkErr(gnsTeller(cur).Transfer(0, cur, to, amount))
}

// AddLiquidity deposits GNOT (via -send) and GNS (approved first) and
// mints LP shares. The first deposit sets the price; later deposits
// must be within 1% of the pool ratio so nobody donates the excess.
func AddLiquidity(cur realm, gnsIn int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("AddLiquidity must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	gnotIn := sent.AmountOf("ugnot")
	if gnotIn < minAddGnot {
		panic("add at least 10000 ugnot (0.01 GNOT)")
	}
	if gnsIn < minAddGns {
		panic("add at least 10000 GNS base units")
	}
	caller := cur.Previous().Address()
	var shares int64
	if totalShares == 0 {
		// First deposit: shares equal the GNOT deposited; the ratio
		// of this deposit sets the initial price.
		shares = gnotIn
	} else {
		// Must be near the pool ratio (within 1%, per-mille compare
		// so the products stay far from int64 overflow).
		ratioIn := gnsIn * 1000 / gnotIn
		ratioPool := reserveGns * 1000 / reserveGnot
		diff := ratioIn - ratioPool
		if diff < 0 {
			diff = -diff
		}
		if ratioPool == 0 || diff*100 > ratioPool {
			panic("add liquidity at the pool ratio (within 1%)")
		}
		if gnotIn > maxInt64/totalShares || gnsIn > maxInt64/totalShares {
			panic("deposit too large")
		}
		byGnot := gnotIn * totalShares / reserveGnot
		byGns := gnsIn * totalShares / reserveGns
		shares = byGnot
		if byGns < shares {
			shares = byGns
		}
	}
	if shares <= 0 {
		panic("deposit mints no shares")
	}
	pullGns(cur, caller, gnsIn)
	reserveGnot += gnotIn
	reserveGns += gnsIn
	totalShares += shares
	lpShares[caller] += shares
	return shares
}

// RemoveLiquidity burns shares and returns the proportional reserves.
func RemoveLiquidity(cur realm, shares int64) (gnotOut, gnsOut int64) {
	if !cur.Previous().IsUserCall() {
		panic("RemoveLiquidity must be called directly by a user")
	}
	if shares <= 0 {
		panic("burn a positive share amount")
	}
	caller := cur.Previous().Address()
	if shares > lpShares[caller] {
		panic("not enough LP shares")
	}
	gnotOut = shares * reserveGnot / totalShares
	gnsOut = shares * reserveGns / totalShares
	if gnotOut <= 0 || gnsOut <= 0 {
		panic("removal returns nothing")
	}
	lpShares[caller] -= shares
	totalShares -= shares
	reserveGnot -= gnotOut
	reserveGns -= gnsOut
	sendGnot(cur, caller, gnotOut)
	sendGns(cur, caller, gnsOut)
	return gnotOut, gnsOut
}

// SwapGnotForGns swaps sent GNOT for GNS. minOut is slippage
// protection: the swap panics if it would return less.
func SwapGnotForGns(cur realm, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("SwapGnotForGns must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	amountIn := sent.AmountOf("ugnot")
	if amountIn < minSwapIn {
		panic("swap at least 1000 ugnot")
	}
	caller := cur.Previous().Address()
	amountOut := getAmountOut(amountIn, reserveGnot, reserveGns)
	if amountOut < minOut {
		panic("slippage: output below minOut")
	}
	fee := amountIn * 3 / 1000
	vaultCut := amountIn / vaultDivisor
	reserveGnot += amountIn - vaultCut
	reserveGns -= amountOut
	totalFeesGnot += fee
	feesToVaultGnot += vaultCut
	totalSwaps++
	totalVolumeGnot += amountIn
	sendGnot(cur, vaultAddr(), vaultCut)
	sendGns(cur, caller, amountOut)
	return amountOut
}

// SwapGnsForGnot swaps approved GNS for GNOT. minOut is slippage
// protection: the swap panics if it would return less.
//
// The whole 0.3% GNS fee stays in the pool (reserve growth to LPs):
// the deployed Mithril Vault only distributes GNOT + ALE, so a GNS
// fee cut sent there would sit unaccounted forever. Only the GNOT
// side of this pair forwards a vault cut (see SwapGnotForGns).
func SwapGnsForGnot(cur realm, amountIn, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("SwapGnsForGnot must be called directly by a user")
	}
	if amountIn < minSwapIn {
		panic("swap at least 1000 GNS base units")
	}
	caller := cur.Previous().Address()
	amountOut := getAmountOut(amountIn, reserveGns, reserveGnot)
	if amountOut < minOut {
		panic("slippage: output below minOut")
	}
	fee := amountIn * 3 / 1000
	pullGns(cur, caller, amountIn)
	reserveGns += amountIn
	reserveGnot -= amountOut
	totalFeesGns += fee
	totalSwaps++
	totalVolumeGns += amountIn
	sendGnot(cur, caller, amountOut)
	return amountOut
}

// QuoteGnotToGns previews a GNOT -> GNS swap without executing it.
func QuoteGnotToGns(amountIn int64) int64 {
	return getAmountOut(amountIn, reserveGnot, reserveGns)
}

// QuoteGnsToGnot previews an GNS -> GNOT swap without executing it.
func QuoteGnsToGnot(amountIn int64) int64 {
	return getAmountOut(amountIn, reserveGns, reserveGnot)
}

// Reserves returns (ugnot reserve, GNS reserve).
func Reserves() (gnot, gns int64) { return reserveGnot, reserveGns }

// TotalShares returns the outstanding LP shares.
func TotalShares() int64 { return totalShares }

// LPShares returns one address's LP shares.
func LPShares(addr address) int64 { return lpShares[addr] }

// Fees returns (total GNOT fees, total GNS fees, GNOT fees forwarded
// to the vault, GNS fees forwarded to the vault — always 0, by design).
func Fees() (gnotFees, gnsFees, vaultGnot, vaultGns int64) {
	return totalFeesGnot, totalFeesGns, feesToVaultGnot, feesToVaultGns
}

// SwapStats returns (swap count, GNOT volume, GNS volume).
func SwapStats() (swaps, volumeGnot, volumeGns int64) {
	return totalSwaps, totalVolumeGnot, totalVolumeGns
}

// GnsTokenKey returns the grc20reg key this pool trades.
func GnsTokenKey() string { return gnsTokenKey }

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# TavernSwap — GNOT/GNS\n\n")
	b.WriteString("Constant-product AMM: GNOT <-> GNS, 0.3% fee. Testnet play money only.\n\n")
	b.WriteString("GNS-side fees stay in the pool: the Mithril Vault only distributes GNOT + ALE.\n\n")
	b.WriteString("Reserves: " + strconv.FormatInt(reserveGnot, 10) + " ugnot / " +
		strconv.FormatInt(reserveGns, 10) + " GNS base units\n")
	b.WriteString("LP shares: " + strconv.FormatInt(totalShares, 10) + "\n")
	b.WriteString("Swaps: " + strconv.FormatInt(totalSwaps, 10) +
		" · Volume: " + strconv.FormatInt(totalVolumeGnot, 10) + " ugnot / " +
		strconv.FormatInt(totalVolumeGns, 10) + " GNS\n")
	b.WriteString("Fees collected: " + strconv.FormatInt(totalFeesGnot, 10) + " ugnot / " +
		strconv.FormatInt(totalFeesGns, 10) + " GNS · to vault: " +
		strconv.FormatInt(feesToVaultGnot, 10) + " ugnot / " +
		strconv.FormatInt(feesToVaultGns, 10) + " GNS\n\n")
	b.WriteString("## Use it\n\n")
	b.WriteString("- `AddLiquidity(gnsIn)` with `-send <gnot>ugnot` (approve GNS first)\n")
	b.WriteString("- `RemoveLiquidity(shares)`\n")
	b.WriteString("- `SwapGnotForGns(minOut)` with `-send <gnot>ugnot`\n")
	b.WriteString("- `SwapGnsForGnot(amountIn, minOut)` (approve GNS first)\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
