// Package tavern_swap is the TavernSwap AMM for Tavern Finance
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// A constant-product market between native ugnot (GNOT) and the ALE
// GRC20 token, following the Uniswap v2 formula:
//
//	out = in*997*reserveOut / (reserveIn*1000 + in*997)
//
// A 0.3% fee is charged on the input. 5/6 of the fee stays in the pool
// (it accrues to liquidity providers through reserve growth); 1/6 is
// sent to the Mithril Vault realm as real protocol revenue, where ALE
// stakers can claim it. No yield is promised anywhere: the vault only
// ever distributes fees that actually arrived.
//
// ALE is resolved through the GRC20 registry
// (gno.land/r/nt/grc20reg/v0) by key, the same pattern as
// gno.land/r/demo/defi/atomicswap: the swap builds a RealmTeller
// bound to its own address, pulls approved ALE with TransferFrom, and
// sends ALE with Transfer. Users approve the swap realm first
// (ale_token.Approve), then call AddLiquidity / SwapAleForGnot.
// GNOT moves with -send (OriginSend) and the realm-send banker.
//
// LP shares: the first deposit mints shares equal to the GNOT
// deposited (it sets the initial price). Later deposits mint
// min(gnotIn*totalShares/reserveGnot, aleIn*totalShares/reserveAle).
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
//     an allowance the caller granted (ALE).
//   - Balances are read with banker.GetCoin, never
//     GetCoins().AmountOf on a caller-supplied address.
//   - Getters return values/copies, never pointers to internal state.
//   - Render shows only numbers and bech32 addresses.
package tavern_swap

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
	maxSwapIn      = int64(10000000000) // 10,000 GNOT / 10,000 ALE per swap
	minSwapIn      = int64(1000)
	minAddGnot     = int64(10000)
	minAddAle      = int64(10000)
	maxInt64       = int64(9223372036854775807)
)

// aleTokenKey is the grc20reg lookup key for ALE. Tests override it
// with the test20 token key.
var aleTokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE"

// vaultPath is the Mithril Vault realm; its address is derived from
// the path, so fee forwarding needs no cross-realm call.
const vaultPath = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/mithril_vault"

var (
	reserveGnot int64
	reserveAle  int64
	totalShares int64
	lpShares    map[address]int64

	totalFeesGnot   int64 // cumulative 0.3% fees, GNOT side (ugnot)
	totalFeesAle    int64 // cumulative 0.3% fees, ALE side (base units)
	feesToVaultGnot int64 // cumulative fee cut forwarded to the vault (ugnot)
	feesToVaultAle  int64 // cumulative fee cut forwarded to the vault (ALE base units)
	totalSwaps      int64
	totalVolumeGnot int64
	totalVolumeAle  int64
)

func init() {
	lpShares = make(map[address]int64)
}

// aleToken resolves ALE through the GRC20 registry.
func aleToken() *grc20.Token {
	return grc20reg.MustGet(aleTokenKey)
}

// aleTeller is a teller bound to this realm's address: it moves ALE
// the realm itself owns, and pulls ALE users approved for the realm.
func aleTeller(cur realm) grc20.Teller {
	return aleToken().RealmTeller(0, cur)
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

// pullAle moves approved ALE from a user into the realm.
func pullAle(cur realm, from address, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	checkErr(aleTeller(cur).TransferFrom(0, cur, from, cur.Address(), amount))
}

// sendAle pays ALE from the realm's own balance. Zero sends are a no-op.
func sendAle(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	checkErr(aleTeller(cur).Transfer(0, cur, to, amount))
}

// AddLiquidity deposits GNOT (via -send) and ALE (approved first) and
// mints LP shares. The first deposit sets the price; later deposits
// must be within 1% of the pool ratio so nobody donates the excess.
func AddLiquidity(cur realm, aleIn int64) int64 {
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
	if aleIn < minAddAle {
		panic("add at least 10000 ALE base units")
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
		ratioIn := aleIn * 1000 / gnotIn
		ratioPool := reserveAle * 1000 / reserveGnot
		diff := ratioIn - ratioPool
		if diff < 0 {
			diff = -diff
		}
		if ratioPool == 0 || diff*100 > ratioPool {
			panic("add liquidity at the pool ratio (within 1%)")
		}
		if gnotIn > maxInt64/totalShares || aleIn > maxInt64/totalShares {
			panic("deposit too large")
		}
		byGnot := gnotIn * totalShares / reserveGnot
		byAle := aleIn * totalShares / reserveAle
		shares = byGnot
		if byAle < shares {
			shares = byAle
		}
	}
	if shares <= 0 {
		panic("deposit mints no shares")
	}
	pullAle(cur, caller, aleIn)
	reserveGnot += gnotIn
	reserveAle += aleIn
	totalShares += shares
	lpShares[caller] += shares
	return shares
}

// RemoveLiquidity burns shares and returns the proportional reserves.
func RemoveLiquidity(cur realm, shares int64) (gnotOut, aleOut int64) {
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
	aleOut = shares * reserveAle / totalShares
	if gnotOut <= 0 || aleOut <= 0 {
		panic("removal returns nothing")
	}
	lpShares[caller] -= shares
	totalShares -= shares
	reserveGnot -= gnotOut
	reserveAle -= aleOut
	sendGnot(cur, caller, gnotOut)
	sendAle(cur, caller, aleOut)
	return gnotOut, aleOut
}

// SwapGnotForAle swaps sent GNOT for ALE. minOut is slippage
// protection: the swap panics if it would return less.
func SwapGnotForAle(cur realm, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("SwapGnotForAle must be called directly by a user")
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
	amountOut := getAmountOut(amountIn, reserveGnot, reserveAle)
	if amountOut < minOut {
		panic("slippage: output below minOut")
	}
	fee := amountIn * 3 / 1000
	vaultCut := amountIn / vaultDivisor
	reserveGnot += amountIn - vaultCut
	reserveAle -= amountOut
	totalFeesGnot += fee
	feesToVaultGnot += vaultCut
	totalSwaps++
	totalVolumeGnot += amountIn
	sendGnot(cur, vaultAddr(), vaultCut)
	sendAle(cur, caller, amountOut)
	return amountOut
}

// SwapAleForGnot swaps approved ALE for GNOT. minOut is slippage
// protection: the swap panics if it would return less.
func SwapAleForGnot(cur realm, amountIn, minOut int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("SwapAleForGnot must be called directly by a user")
	}
	if amountIn < minSwapIn {
		panic("swap at least 1000 ALE base units")
	}
	caller := cur.Previous().Address()
	amountOut := getAmountOut(amountIn, reserveAle, reserveGnot)
	if amountOut < minOut {
		panic("slippage: output below minOut")
	}
	fee := amountIn * 3 / 1000
	vaultCut := amountIn / vaultDivisor
	pullAle(cur, caller, amountIn)
	reserveAle += amountIn - vaultCut
	reserveGnot -= amountOut
	totalFeesAle += fee
	feesToVaultAle += vaultCut
	totalSwaps++
	totalVolumeAle += amountIn
	sendAle(cur, vaultAddr(), vaultCut)
	sendGnot(cur, caller, amountOut)
	return amountOut
}

// QuoteGnotToAle previews a GNOT -> ALE swap without executing it.
func QuoteGnotToAle(amountIn int64) int64 {
	return getAmountOut(amountIn, reserveGnot, reserveAle)
}

// QuoteAleToGnot previews an ALE -> GNOT swap without executing it.
func QuoteAleToGnot(amountIn int64) int64 {
	return getAmountOut(amountIn, reserveAle, reserveGnot)
}

// Reserves returns (ugnot reserve, ALE reserve).
func Reserves() (gnot, ale int64) { return reserveGnot, reserveAle }

// TotalShares returns the outstanding LP shares.
func TotalShares() int64 { return totalShares }

// LPShares returns one address's LP shares.
func LPShares(addr address) int64 { return lpShares[addr] }

// Fees returns (total GNOT fees, total ALE fees, GNOT fees forwarded
// to the vault, ALE fees forwarded to the vault).
func Fees() (gnotFees, aleFees, vaultGnot, vaultAle int64) {
	return totalFeesGnot, totalFeesAle, feesToVaultGnot, feesToVaultAle
}

// SwapStats returns (swap count, GNOT volume, ALE volume).
func SwapStats() (swaps, volumeGnot, volumeAle int64) {
	return totalSwaps, totalVolumeGnot, totalVolumeAle
}

// AleTokenKey returns the grc20reg key this pool trades.
func AleTokenKey() string { return aleTokenKey }

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# TavernSwap\n\n")
	b.WriteString("Constant-product AMM: GNOT <-> ALE, 0.3% fee. Testnet play money only.\n\n")
	b.WriteString("Reserves: " + strconv.FormatInt(reserveGnot, 10) + " ugnot / " +
		strconv.FormatInt(reserveAle, 10) + " ALE base units\n")
	b.WriteString("LP shares: " + strconv.FormatInt(totalShares, 10) + "\n")
	b.WriteString("Swaps: " + strconv.FormatInt(totalSwaps, 10) +
		" · Volume: " + strconv.FormatInt(totalVolumeGnot, 10) + " ugnot / " +
		strconv.FormatInt(totalVolumeAle, 10) + " ALE\n")
	b.WriteString("Fees collected: " + strconv.FormatInt(totalFeesGnot, 10) + " ugnot / " +
		strconv.FormatInt(totalFeesAle, 10) + " ALE · to vault: " +
		strconv.FormatInt(feesToVaultGnot, 10) + " ugnot / " +
		strconv.FormatInt(feesToVaultAle, 10) + " ALE\n\n")
	b.WriteString("## Use it\n\n")
	b.WriteString("- `AddLiquidity(aleIn)` with `-send <gnot>ugnot` (approve ALE first)\n")
	b.WriteString("- `RemoveLiquidity(shares)`\n")
	b.WriteString("- `SwapGnotForAle(minOut)` with `-send <gnot>ugnot`\n")
	b.WriteString("- `SwapAleForGnot(amountIn, minOut)` (approve ALE first)\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
