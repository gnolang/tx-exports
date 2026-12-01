// Package bank is The Waag's flagship oracle consumer (ledger O25): a WUSD
// money market where savers deposit Waag Dollars to earn interest and
// borrowers lock GNOT collateral to borrow them. Every risk decision reads
// the live waag oracle median, so the oracle stays structurally load-bearing:
// the debt is dollar-denominated while the collateral is GNOT, and the price
// never cancels out.
//
// ---- The three ledgers this realm keeps ----------------------------------
//
//  1. WUSD, the bank's own dollar (ledger O27: "Waag Dollar", GRC20 v0, 6
//     decimals), hosted INSIDE this realm after the canonical foo20 pattern.
//     The realm holds the grc20 PrivateLedger, so it moves pool dollars
//     directly; the ledger never leaves this package (it is the mint
//     authority, exactly like a banker).
//  2. GNOT collateral, held natively at the realm address. Incoming GNOT is
//     read ONLY from unsafe.OriginSend(); outgoing GNOT goes through a
//     banker.NewBanker(banker.BankerTypeRealmSend, cur) constructed FRESH IN
//     EACH CALL and never stored in realm state (banker.gno SECURITY: a
//     stored banker is an irrevocable grant that outlives every access
//     check; only BankerTypeOriginSend is even nominally persistable, and
//     this realm never uses it).
//  3. Accounting numbers (totals, shares, reserve) that must reconcile
//     against the first two at all times - see custody_test.gno:
//     WUSD:  balance(pool) >= totalSupplied + reserveMicro - totalBorrowed
//     GNOT:  balance(pool) >= totalCollateralUgnot
//     Both are ">=" in general because anyone can donate to the realm
//     address directly; donations are orphaned dust, they never change the
//     share price (pricing uses the accounting totals, not the balances).
//
// ---- Where the dollars come from (ledger O26 + O28) -----------------------
//
// At deploy, init() mints the opening batch of 1,000 WUSD (O26/O27) into the
// pool as the founding saver. Those seed shares are locked BY CONSTRUCTION:
// they live in totalShares but belong to no address, so no caller - not even
// the deployer - can ever redeem them, and the first-depositor rounding
// attack is dead (shares.gno). Borrowing NEVER mints (O26): a borrow moves
// dollars out of the supplied pool, a repay moves them back. After the seed,
// new dollars enter circulation only through the permissionless testnet
// faucet (O28), capped per call at lendmath.MaxAmountMicro so every minted
// amount is a legal lendmath operand. WUSD supply is unbounded testnet play
// money; its job is to prove the mechanics and the oracle dependency, not to
// be scarce.
//
// ---- Frozen-feed policy (generalizes the proven demo/vault v1 gate) -------
//
// oracle.GetPrice PANICS when the feed cannot be trusted, and a panic
// crossing a realm boundary cannot be caught in production, so this realm
// NEVER catches: it CHECKS FIRST (feedAnswering, see feed.gno) and only then
// calls. Risk-creating entries that price collateral - Borrow,
// RemoveCollateral, Liquidate - refuse while the feed is frozen. Exits and
// non-pricing entries - Repay, Withdraw, Deposit, AddCollateral, Faucet -
// stay open always: the feed is never a hostage-taker. Interest accrual is
// price-free (utilization only), so it runs in every state.
// "We freeze before we lie."
//
// ---- Numbers (ledger O27, owner-approved; v1 constants per O24) ------------
//
// 70% max LTV, liquidation trigger at 75% of collateral value, 10%
// liquidator bonus, 50% close factor, borrow APR 10% -> 100% linear in
// utilization, per-block integer accrual, savers 90% / protocol 10%. All of
// it lives in lendmath (independently cross-checked, m7_lendmath_crosscheck
// .py); this realm orchestrates and adds only custody, guards, and the two
// index conversions lendmath deliberately does not know about (borrow shares
// and the pool cash identity). DEMO PARAMETERS, NOT A PROMISE OF RETURNS.
package bank

import (
	"strconv"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/lendmath/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// ---- Constants --------------------------------------------------------------

// Asset is the collateral feed this bank consumes. The debt side is WUSD,
// which needs no feed: one WUSD is one dollar by definition of the product.
const Asset = "GNOT"

// OraclePath is informational (rendered in help text).
const OraclePath = "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"

// SeedMicroWUSD is the O26 founding deposit: 1,000 WUSD (6 decimals),
// exactly half of lendmath.MaxPoolTotalMicro, minted once at deploy and
// locked forever.
const SeedMicroWUSD = int64(1000000000)

// WUSDName / WUSDSymbol / WUSDDecimals are the O27 token identity.
const (
	WUSDName     = "Waag Dollar"
	WUSDSymbol   = "WUSD"
	WUSDDecimals = 6
)

// ---- Events -------------------------------------------------------------------

const (
	SeedEvent             = "BankSeeded"
	FaucetEvent           = "BankFaucetMint"
	DepositEvent          = "BankDeposit"
	WithdrawEvent         = "BankWithdraw"
	CollateralAddedEvent  = "BankCollateralAdded"
	CollateralPulledEvent = "BankCollateralRemoved"
	BorrowEvent           = "BankBorrow"
	RepayEvent            = "BankRepay"
	LiquidateEvent        = "BankLiquidated"
)

// ---- Types & state --------------------------------------------------------------

// vault is one borrower's position. Stored as a POINTER in the avl.Tree (same
// reason as the demo vault's positions: tree values are `any`, a by-value
// struct would hand back copies and mutations would vanish).
//
// Debt is NOT stored as a number: it is derived from borrowShares against the
// global debt index (totalBorrowed/totalBorrowShares), so every borrower's
// debt grows with accrued interest automatically, with no per-user loop. This
// is the index pattern ale_lend runs live on Onyx (receipted source,
// gfeed-runs/m6_ale_lend_source.gno.txt).
type vault struct {
	collateralUgnot int64 // GNOT locked at the realm address, [0, MaxCollateralUgnot]
	borrowShares    int64 // debt index shares; debt = shares*totalBorrowed/totalBorrowShares
}

var (
	// Token is the WUSD GRC20 token, exported for readers (gnoweb, the
	// registry, other realms). ledger is the mint authority and is NEVER
	// exported, never stored anywhere else, never handed to foreign code.
	Token  *grc20.Token
	ledger *grc20.PrivateLedger

	// poolAddr is the realm's own address, captured once in init. It is the
	// custodian of the pool's WUSD (in Token's ledger) and of all locked
	// GNOT (natively). An address is data, not authority: storing it is
	// nothing like storing a banker.
	poolAddr address

	// WUSD savings pool (all micro-WUSD). totalShares INCLUDES seedShares;
	// seedShares belong to no address and can never be redeemed.
	totalSupplied int64
	totalShares   int64
	seedShares    int64

	// WUSD debt index (all micro-WUSD). totalBorrowed grows with accrual;
	// per-user debt is derived (see vault).
	totalBorrowed     int64
	totalBorrowShares int64

	// reserveMicro is the protocol's 10% cut of interest (O27). It
	// accumulates forever; v1 has NO withdrawal for it - no admin key, no
	// privileged call. Fewer powers, smaller rug.
	reserveMicro int64

	// GNOT custody counter, ugnot. Reconciles against the realm's native
	// balance (custody_test.gno).
	totalCollateralUgnot int64

	// lastAccrualHeight is where interest has been accrued through.
	lastAccrualHeight int64

	saverShares avl.Tree // address.String() -> int64 (redeemable shares only)
	vaults      avl.Tree // address.String() -> *vault
)

// ---- Init: token, registry, seed (runs exactly once, at first instantiation) ----

func init(cur realm) {
	// Single-token realm: id 0 cannot collide (grc20 NewToken doc).
	Token, ledger = grc20.NewToken(WUSDName, WUSDSymbol, WUSDDecimals, 0, cur)
	poolAddr = cur.Address()

	// O26: the protocol is the founding saver. Mint the seed into the pool
	// and lock it by construction - seedShares enter totalShares but no
	// address's saverShares, so nothing can ever redeem them.
	checkErr(ledger.Mint(poolAddr, SeedMicroWUSD))
	totalSupplied = SeedMicroWUSD
	totalShares = SeedMicroWUSD
	seedShares = SeedMicroWUSD

	lastAccrualHeight = runtime.ChainHeight()

	grc20reg.Register(cross(cur), Token, "")

	chain.Emit(
		SeedEvent,
		"pool", poolAddr.String(),
		"seed_micro_wusd", strconv.FormatInt(SeedMicroWUSD, 10),
		"seed_shares", strconv.FormatInt(seedShares, 10),
		"locked", "forever",
	)
}

// ---- Small custody helpers ------------------------------------------------------

// checkErr turns a grc20 ledger error into a loud revert. The bank never
// continues past a failed money move.
func checkErr(err error) {
	if err != nil {
		panic("bank: WUSD ledger refused the move: " + err.Error())
	}
}

// sendGnot pays ugnot from the pool to `to`. The banker is constructed FRESH
// HERE, EVERY CALL, and never stored (banker.gno SECURITY note; the package
// doc explains why). Zero sends are a no-op.
func sendGnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(poolAddr, to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// moveWUSD moves bank dollars between two addresses inside the bank's own
// token. Safe to call with the pool as either side: the ledger IS the token's
// state. Panics on any error (insufficient balance, invalid address).
func moveWUSD(from, to address, amount int64) {
	if amount <= 0 {
		return
	}
	checkErr(ledger.Transfer(from, to, amount))
}

// sentUGNOT reads the GNOT attached to the calling transaction - the ONLY
// way native coins enter this realm (ale_lend's proven pattern). Anything
// else attached (other denoms, mixed sends) is refused, not guessed at.
func sentUGNOT() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("bank: send exactly one coin type with this call: ugnot")
	}
	amount := sent.AmountOf("ugnot")
	if amount <= 0 {
		panic("bank: sent coins are not ugnot (or not positive)")
	}
	return amount
}

// refuseSentCoins rejects native coins attached to a call that expects
// none (every entry except AddCollateral). Without this the transaction
// would SUCCEED and silently absorb the coins as an orphaned donation to
// the pool; with it the transaction reverts and the sender keeps them
// (only the fee is spent). Found by the M7.4 security pass.
func refuseSentCoins(op string) {
	if len(unsafe.OriginSend()) > 0 {
		panic("bank: " + op + " takes no coins - the attached send would be orphaned; " +
			"only AddCollateral accepts GNOT")
	}
}

// ---- Pool accounting ------------------------------------------------------------

// poolCash is the WUSD the pool can pay out right now: what savers and the
// reserve are credited, minus what borrowers owe. Accrual leaves it unchanged
// (interest is a receivable until repaid); every money-moving operation
// preserves the reconciliation balance(pool) >= poolCash().
func poolCash() int64 {
	return totalSupplied + reserveMicro - totalBorrowed
}

// debtOf derives one borrower's current debt from the debt index. Floor:
// a borrower is never charged a fraction of a micro-dollar they do not owe.
// Overflow: shares*totalBorrowed <= 2e9*2e9 = 4e18 < 9.22e18 (both are
// lendmath-validated totals).
func debtOf(who address) int64 {
	v := getVault(who)
	if v == nil || v.borrowShares == 0 || totalBorrowShares == 0 {
		return 0
	}
	return v.borrowShares * totalBorrowed / totalBorrowShares
}

// getVault returns the caller's vault pointer, or nil if they never had one.
func getVault(who address) *vault {
	v, ok := vaults.Get(who.String()).(*vault)
	if !ok {
		return nil
	}
	return v
}

// mustVault returns the vault, creating an empty one on first touch.
func mustVault(who address) *vault {
	v := getVault(who)
	if v == nil {
		v = &vault{}
		vaults.Set(who.String(), v)
	}
	return v
}

// saverSharesOf returns an address's redeemable savings shares (never
// includes the locked seed - those belong to nobody).
func saverSharesOf(who address) int64 {
	s, _ := saverShares.Get(who.String()).(int64)
	return s
}

// setSaverShares writes an address's share balance.
func setSaverShares(who address, shares int64) {
	if shares <= 0 {
		saverShares.Remove(who.String())
		return
	}
	saverShares.Set(who.String(), shares)
}

// ---- Interest accrual (price-free: runs in every feed state) ---------------------

// accrue brings the debt index up to the current height. It runs at the top
// of every state-changing call, in chunks of at most lendmath.
// MaxAccrualBlocks (the chunk cap is load-bearing in lendmath's overflow
// proof), recomputing utilization and the curve rate per chunk exactly like
// ale_lend does.
//
// SATURATION AT THE DEMO CAPS. lendmath validates every total against
// MaxPoolTotalMicro, so accrued interest is clamped to the remaining room
// instead of ever producing an out-of-bounds total: at the cap the pool
// stops accruing rather than bricking. Reaching the cap means 2,000 WUSD
// borrowed at ~100% APR for about a year - orders of magnitude beyond any
// testnet demo, and a v2 conversation if it ever happened for real.
func accrue() {
	height := runtime.ChainHeight()
	blocks := height - lastAccrualHeight
	if blocks <= 0 {
		return
	}
	lastAccrualHeight = height
	if totalBorrowed == 0 {
		return
	}
	for blocks > 0 {
		chunk := blocks
		if chunk > lendmath.MaxAccrualBlocks {
			chunk = lendmath.MaxAccrualBlocks
		}
		blocks -= chunk

		util := lendmath.UtilizationPPM(totalBorrowed, totalSupplied)
		rate := lendmath.BorrowRatePerBlock(util)
		interest := lendmath.AccrueInterest(totalBorrowed, rate, chunk)
		if interest <= 0 {
			continue
		}
		if room := lendmath.MaxPoolTotalMicro - totalBorrowed; interest > room {
			interest = room
		}
		if interest <= 0 {
			continue
		}
		totalBorrowed += interest

		savers, protocol := lendmath.SplitInterest(interest)
		if room := lendmath.MaxPoolTotalMicro - totalSupplied; savers > room {
			protocol += savers - room
			savers = room
		}
		totalSupplied += savers
		reserveMicro += protocol
	}
}

// ---- WUSD faucet + token surface (O28) -------------------------------------------

// Faucet mints testnet play dollars to the caller. PERMISSIONLESS ON
// PURPOSE (ledger O28): WUSD is demo money, its supply is unbounded and
// disclosed as such; the faucet exists so anyone can become a saver and so
// borrowers can source the extra dollars an interest-bearing repayment
// needs. The per-call cap is lendmath.MaxAmountMicro (1,000 WUSD), which
// keeps every minted amount a legal single-operation operand everywhere in
// the bank. No cooldown, no admin: there is nothing privileged to protect.
func Faucet(cur realm, amountMicroWUSD int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Faucet requires a direct user call")
	}
	refuseSentCoins("Faucet")
	lendmath.MustValidAmount(amountMicroWUSD)
	who := caller.Address()
	checkErr(ledger.Mint(who, amountMicroWUSD))
	chain.Emit(
		FaucetEvent,
		"to", who.String(),
		"amount_micro_wusd", strconv.FormatInt(amountMicroWUSD, 10),
	)
}

// Transfer moves the caller's own WUSD to another address (the foo20-style
// public wrapper; the bank resolves the caller itself, so no approvals are
// needed for this direct move).
func Transfer(cur realm, to address, amount int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("bank: Transfer requires a direct user call")
	}
	refuseSentCoins("Transfer")
	if amount <= 0 {
		panic("bank: transfer amount must be positive")
	}
	checkErr(ledger.Transfer(caller.Address(), to, amount))
}

// BalanceOf is the WUSD balance of an address.
func BalanceOf(who address) int64 { return Token.BalanceOf(who) }

// TotalSupply is the total WUSD in existence (seed + all faucet mints).
func TotalSupply() int64 { return Token.TotalSupply() }

// GetDecimals returns the WUSD decimal count (6).
func GetDecimals() int64 { return int64(Token.GetDecimals()) }

// PoolAddress is the custodian address of the pool (the realm itself).
func PoolAddress() address { return poolAddr }

// ---- Read-only pool getters -------------------------------------------------------

// PoolSnapshot returns the pool's accounting in one call:
// (totalSupplied, totalBorrowed, reserveMicro, poolCash, totalShares,
// totalCollateralUgnot, lastAccrualHeight) - all micro-units.
func PoolSnapshot() (supplied, borrowed, reserve, cash, shares, collateralUgnot, accruedThrough int64) {
	return totalSupplied, totalBorrowed, reserveMicro, poolCash(), totalShares, totalCollateralUgnot, lastAccrualHeight
}

// CurrentRates returns (utilizationPPM, borrowAPRPPM, borrowRatePerBlock)
// at the last accrual state. Price-free; always safe to call.
func CurrentRates() (utilPPM, aprPPM, ratePPB int64) {
	utilPPM = lendmath.UtilizationPPM(totalBorrowed, totalSupplied)
	aprPPM = lendmath.BorrowAPRPPM(utilPPM)
	ratePPB = lendmath.BorrowRatePerBlock(utilPPM)
	return utilPPM, aprPPM, ratePPB
}

// SeedSharesLocked is the permanently unredeemable founding deposit (O26).
func SeedSharesLocked() int64 { return seedShares }

// SaverSharesOf is the redeemable share balance of an address.
func SaverSharesOf(who address) int64 { return saverSharesOf(who) }

// SaverBalanceMicro values an address's shares in micro-WUSD at the current
// share price. Price-free; always safe to call.
func SaverBalanceMicro(who address) int64 {
	s := saverSharesOf(who)
	if s == 0 {
		return 0
	}
	return lendmath.AmountForWithdraw(s, totalShares, totalSupplied)
}

// CollateralOf returns an address's locked GNOT in ugnot.
func CollateralOf(who address) int64 {
	v := getVault(who)
	if v == nil {
		return 0
	}
	return v.collateralUgnot
}

// DebtOf returns an address's current WUSD debt in micro-units.
func DebtOf(who address) int64 { return debtOf(who) }

// HealthFactorOf returns the position health factor x100 (100 = 1.00) using
// the liquidation threshold, or -1 when the feed is frozen (a read must
// never panic on a dead oracle and never guess a number), or
// lendmath.NoDebtHealthFactor100 for a debt-free position.
func HealthFactorOf(who address) int64 {
	debt := debtOf(who)
	if debt == 0 {
		return lendmath.NoDebtHealthFactor100
	}
	if !feedAnswering() {
		return -1
	}
	return lendmath.HealthFactor100(CollateralOf(who), gnotPrice(), debt)
}
