// Package ale_lend is the AleLend lending pool for Tavern Finance
// (Gnome Tavern Hackathon, Onyx testnet only — play money, no value).
//
// Supply GNOT to earn interest; borrow GNOT against ALE collateral.
//
// Interest accrues per block. The borrow rate per block (scaled by
// 1e9) is 100 + utilization*400, where utilization is the borrowed
// share of supplied GNOT; at 5,256,000 blocks/year that is roughly a
// 50%-250% demo APR, deliberately high so accrual is visible over a
// demo session. 10% of interest is kept as pool reserve; 90% goes to
// suppliers. Rates are demo parameters, not a promise of returns.
//
// Accounting is share-based and exact in integers:
//   - supply shares: deposit D mints D*totalShares/totalSupplied.
//   - borrow shares: borrowing B mints B*totalShares/totalBorrowed.
//   - accrue() grows totalBorrowed and totalSupplied (90%) + reserve
//     (10%), so suppliers and borrowers are repriced together.
//
// Invariant: pool GNOT balance = totalSupplied + reserve - totalBorrowed.
// Rounding dust (under 1 ugnot per operation) stays in the pool.
//
// Collateral: ALE, priced by an owner-set feed (alePrice ugnot per
// 1 ALE, default 100,000 = 0.1 GNOT). The feed is a manual testnet
// placeholder, not a decentralised oracle — it is labelled as such
// in the UI. Collateral factor 50%: borrows must keep the health
// factor (collateral value * 50% / debt) at or above 1.00.
//
// Liquidation is DEFERRED to v2 (see README/SUBMISSION.md): with no
// liquidator, an underwater position cannot be closed by anyone but
// the borrower repaying. v1 mitigates with the 50% factor, the
// owner-set price, and testnet-only play money. Positions show their
// live health factor so the risk is visible.
//
// Integer safety: pool totals are capped at 1,000,000,000 ugnot
// (1,000 GNOT) each, so every share multiplication fits int64.
// Interest accrues in 10,000-block chunks with a split product.
//
// ALE is resolved through the GRC20 registry by key (same pattern as
// TavernSwap); collateral is pulled with TransferFrom after the user
// approves this realm, and returned with Transfer.
//
// Security notes (see docs/resources/gno-security-guide.md):
//   - Every state-changing entry requires cur.Previous().IsUserCall()
//     and reads GNOT only from unsafe.OriginSend().
//   - Getters return values/copies, never pointers to internal state.
//   - Render shows only numbers and bech32 addresses.
package ale_lend

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Interest and risk parameters.
const (
	rateScale       = int64(1000000000) // rates are per-block, scaled by 1e9
	baseRate        = int64(100)        // borrow rate at 0% utilization (per 1e9/block)
	slopeRate       = int64(400)        // extra borrow rate at 100% utilization
	reserveFactor   = int64(10)         // 10% of interest kept as reserve
	collateralBps   = int64(5000)       // collateral factor 50% (in bps of 10000)
	minHealth100    = int64(100)        // minimum health factor (x100) to borrow / remove collateral
	maxPoolTotal    = int64(1000000000) // 1,000 GNOT cap on totalSupplied / totalBorrowed
	accrueChunk     = int64(10000)      // blocks per interest-accrual chunk
	aleUnit         = int64(1000000)    // ALE base units per 1 ALE
	defaultAlePrice = int64(100000)     // 0.1 GNOT per ALE (ugnot per 1 ALE)
	maxAlePrice     = int64(10000000)   // 10 GNOT per ALE (owner-feed sanity bound)
)

// aleTokenKey is the grc20reg lookup key for ALE. Tests override it
// with the test20 token key.
var aleTokenKey = "gno.land/r/g1wxpdsh7kt77eg4pm4wc2jx9lm5q5afnx6y053r/ale_token.ALE"

var (
	owner             address
	alePrice          int64
	totalSupplied     int64 // GNOT owed to suppliers (interest-bearing)
	totalBorrowed     int64 // GNOT owed by borrowers (interest-bearing)
	totalSupplyShares int64
	totalBorrowShares int64
	reserve           int64 // GNOT kept from interest (protocol reserve)
	lastAccrualHeight int64

	supplyShares map[address]int64
	borrowShares map[address]int64
	collateral   map[address]int64 // ALE base units locked per borrower
)

func init(cur realm) {
	owner = cur.Previous().Address()
	alePrice = defaultAlePrice
	lastAccrualHeight = runtime.ChainHeight()
	supplyShares = make(map[address]int64)
	borrowShares = make(map[address]int64)
	collateral = make(map[address]int64)
}

// aleToken resolves ALE through the GRC20 registry.
func aleToken() *grc20.Token {
	return grc20reg.MustGet(aleTokenKey)
}

// aleTeller is a teller bound to this realm's address.
func aleTeller(cur realm) grc20.Teller {
	return aleToken().RealmTeller(0, cur)
}

// sendGnot pays ugnot from the realm. Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// aleValue converts ALE base units to ugnot at the current feed price,
// splitting the product so it cannot overflow int64.
func aleValue(aleAmount int64) int64 {
	return aleAmount/aleUnit*alePrice + aleAmount%aleUnit*alePrice/aleUnit
}

// utilizationPPM returns borrowed/supplied in parts per million.
func utilizationPPM() int64 {
	if totalSupplied == 0 {
		return 0
	}
	return totalBorrowed * 1000000 / totalSupplied
}

// borrowRate returns the current borrow rate per block (per 1e9).
func borrowRate() int64 {
	return baseRate + utilizationPPM()*slopeRate/1000000
}

// chunkInterest computes principal*rate*blocks/1e9 with a split
// product: principal <= 1e9 (pool cap), rate <= 500, blocks <= 10000,
// so both terms fit int64.
func chunkInterest(principal, rate, blocks int64) int64 {
	return principal/rateScale*rate*blocks + principal%rateScale*rate*blocks/rateScale
}

// accrue brings interest up to the current block height. It runs at
// the start of every state-changing call.
func accrue() {
	height := runtime.ChainHeight()
	blocks := height - lastAccrualHeight
	if blocks <= 0 {
		return
	}
	lastAccrualHeight = height
	if totalBorrowed == 0 || totalSupplied == 0 {
		return
	}
	for blocks > 0 {
		chunk := blocks
		if chunk > accrueChunk {
			chunk = accrueChunk
		}
		blocks -= chunk
		interest := chunkInterest(totalBorrowed, borrowRate(), chunk)
		if interest <= 0 {
			continue
		}
		totalBorrowed += interest
		totalSupplied += interest * (100 - reserveFactor) / 100
		reserve += interest * reserveFactor / 100
	}
}

// cash returns the GNOT the pool can lend: supplied + reserve - borrowed.
func cash() int64 {
	return totalSupplied + reserve - totalBorrowed
}

// debtOf returns a borrower's current debt in ugnot.
func debtOf(user address) int64 {
	s := borrowShares[user]
	if s == 0 || totalBorrowShares == 0 {
		return 0
	}
	return s * totalBorrowed / totalBorrowShares
}

// supplyOf returns a supplier's current balance in ugnot.
func supplyOf(user address) int64 {
	s := supplyShares[user]
	if s == 0 || totalSupplyShares == 0 {
		return 0
	}
	return s * totalSupplied / totalSupplyShares
}

// HealthFactor returns the health factor x100 (100 = 1.00). With no
// debt it returns 1000000 (effectively infinite).
func HealthFactor(user address) int64 {
	debt := debtOf(user)
	if debt == 0 {
		return 1000000
	}
	value := aleValue(collateral[user])
	return value * collateralBps / 100 / debt
}

// Supply deposits GNOT (via -send) and mints supply shares.
func Supply(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Supply must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	if sent.AmountOf("ugnot") != amount {
		panic("sent amount must equal the supply amount")
	}
	if amount <= 0 {
		panic("supply a positive amount")
	}
	accrue()
	if totalSupplied+amount > maxPoolTotal {
		panic("supply would exceed the 1000 GNOT pool cap")
	}
	caller := cur.Previous().Address()
	var shares int64
	if totalSupplyShares == 0 {
		shares = amount
	} else {
		shares = amount * totalSupplyShares / totalSupplied
	}
	if shares <= 0 {
		panic("supply mints no shares")
	}
	totalSupplied += amount
	totalSupplyShares += shares
	supplyShares[caller] += shares
	return shares
}

// Withdraw burns supply shares and returns the GNOT.
func Withdraw(cur realm, shares int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Withdraw must be called directly by a user")
	}
	if shares <= 0 {
		panic("withdraw a positive share amount")
	}
	accrue()
	caller := cur.Previous().Address()
	if shares > supplyShares[caller] {
		panic("not enough supply shares")
	}
	amount := shares * totalSupplied / totalSupplyShares
	if amount <= 0 {
		panic("withdrawal returns nothing")
	}
	if amount > cash() {
		panic("not enough liquidity: try a smaller withdrawal")
	}
	supplyShares[caller] -= shares
	totalSupplyShares -= shares
	totalSupplied -= amount
	sendGnot(cur, caller, amount)
	return amount
}

// AddCollateral locks approved ALE as borrow collateral.
func AddCollateral(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("AddCollateral must be called directly by a user")
	}
	if amount <= 0 {
		panic("collateral amount must be positive")
	}
	caller := cur.Previous().Address()
	checkErr(aleTeller(cur).TransferFrom(0, cur, caller, cur.Address(), amount))
	collateral[caller] += amount
	return collateral[caller]
}

// RemoveCollateral unlocks ALE, keeping the health factor >= 1.00.
func RemoveCollateral(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("RemoveCollateral must be called directly by a user")
	}
	if amount <= 0 {
		panic("collateral amount must be positive")
	}
	accrue()
	caller := cur.Previous().Address()
	if amount > collateral[caller] {
		panic("not enough locked collateral")
	}
	remaining := collateral[caller] - amount
	if debtOf(caller) > 0 {
		// Health factor after removal must stay >= 1.00:
		// remainingValue * 50% >= debt.
		if aleValue(remaining)*collateralBps/10000 < debtOf(caller) {
			panic("removal would drop the health factor below 1.00")
		}
	}
	collateral[caller] = remaining
	checkErr(aleTeller(cur).Transfer(0, cur, caller, amount))
	return remaining
}

// Borrow takes GNOT against locked ALE collateral.
func Borrow(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Borrow must be called directly by a user")
	}
	if amount <= 0 {
		panic("borrow a positive amount")
	}
	accrue()
	if totalBorrowed+amount > maxPoolTotal {
		panic("borrow would exceed the 1000 GNOT pool cap")
	}
	if amount > cash() {
		panic("not enough liquidity to borrow")
	}
	caller := cur.Previous().Address()
	newDebt := debtOf(caller) + amount
	// Health factor after borrowing must stay >= 1.00:
	// collateralValue * 50% >= newDebt.
	if aleValue(collateral[caller])*collateralBps/10000 < newDebt {
		panic("borrow exceeds the 50% collateral limit")
	}
	var shares int64
	if totalBorrowShares == 0 {
		shares = amount
	} else {
		shares = amount * totalBorrowShares / totalBorrowed
	}
	if shares <= 0 {
		panic("borrow mints no shares")
	}
	totalBorrowed += amount
	totalBorrowShares += shares
	borrowShares[caller] += shares
	sendGnot(cur, caller, amount)
	return shares
}

// Repay returns borrowed GNOT (via -send). Overpayment is refunded.
func Repay(cur realm, amount int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("Repay must be called directly by a user")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("send only ugnot")
	}
	if sent.AmountOf("ugnot") != amount {
		panic("sent amount must equal the repay amount")
	}
	if amount <= 0 {
		panic("repay a positive amount")
	}
	accrue()
	caller := cur.Previous().Address()
	debt := debtOf(caller)
	if debt == 0 {
		panic("nothing to repay")
	}
	shares := borrowShares[caller]
	if amount >= debt {
		// Full repayment: burn all shares, refund the excess.
		borrowShares[caller] = 0
		totalBorrowShares -= shares
		totalBorrowed -= debt
		sendGnot(cur, caller, amount-debt)
		return 0
	}
	// Partial repayment: burn the proportional shares; sub-ugnot
	// rounding dust stays in the pool reserve.
	sharesBurned := amount * totalBorrowShares / totalBorrowed
	debtReduced := sharesBurned * totalBorrowed / totalBorrowShares
	borrowShares[caller] -= sharesBurned
	totalBorrowShares -= sharesBurned
	totalBorrowed -= debtReduced
	reserve += amount - debtReduced
	return debtOf(caller)
}

// SetAlePrice updates the ALE price feed (ugnot per 1 ALE).
// Owner only. The feed is a manual testnet placeholder.
func SetAlePrice(cur realm, price int64) {
	if cur.Previous().Address() != owner {
		panic("only the owner can set the price")
	}
	if price <= 0 || price > maxAlePrice {
		panic("price must be between 1 and 10000000 ugnot per ALE")
	}
	alePrice = price
}

// AlePrice returns the current ALE price (ugnot per 1 ALE).
func AlePrice() int64 { return alePrice }

// Owner returns the deployer address (price-feed authority).
func Owner() address { return owner }

// SupplyBalance returns a supplier's current GNOT balance.
func SupplyBalance(user address) int64 { return supplyOf(user) }

// BorrowBalance returns a borrower's current GNOT debt.
func BorrowBalance(user address) int64 { return debtOf(user) }

// CollateralOf returns a borrower's locked ALE (base units).
func CollateralOf(user address) int64 { return collateral[user] }

// CurrentRates returns (borrow rate per block x1e9, supply rate per
// block x1e9, utilization in parts per million).
func CurrentRates() (borrow, supply, utilization int64) {
	util := utilizationPPM()
	br := borrowRate()
	sr := br * util / 1000000 * (100 - reserveFactor) / 100
	return br, sr, util
}

// PoolStats returns (totalSupplied, totalBorrowed, reserve, cash,
// totalSupplyShares, totalBorrowShares).
func PoolStats() (supplied, borrowed, res, csh, supplySh, borrowSh int64) {
	return totalSupplied, totalBorrowed, reserve, cash(), totalSupplyShares, totalBorrowShares
}

// Render renders the realm for gnoweb. Only numbers and bech32
// addresses are shown; no user-supplied text is ever rendered.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# AleLend\n\n")
	b.WriteString("Lending pool: supply GNOT, borrow GNOT against ALE. Testnet play money only.\n\n")
	b.WriteString("Supplied: " + strconv.FormatInt(totalSupplied, 10) + " ugnot · Borrowed: " +
		strconv.FormatInt(totalBorrowed, 10) + " ugnot · Reserve: " +
		strconv.FormatInt(reserve, 10) + " ugnot · Cash: " +
		strconv.FormatInt(cash(), 10) + " ugnot\n")
	b.WriteString("ALE price: " + strconv.FormatInt(alePrice, 10) + " ugnot per ALE · Collateral factor: 50%\n\n")
	b.WriteString("## Use it\n\n")
	b.WriteString("- `Supply(amount)` with `-send <amount>ugnot` · `Withdraw(shares)`\n")
	b.WriteString("- `AddCollateral(amount)` (approve ALE first) · `RemoveCollateral(amount)`\n")
	b.WriteString("- `Borrow(amount)` · `Repay(amount)` with `-send <amount>ugnot`\n")
	b.WriteString("- Liquidation is deferred to v2; health factors are shown live.\n")
	return b.String()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
