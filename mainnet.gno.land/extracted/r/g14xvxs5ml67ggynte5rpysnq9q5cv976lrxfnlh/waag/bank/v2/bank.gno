// Package bank is the weighhouse v2 bank: a GNOT-backed WUSD CDP on gno.land.
//
// One WUSD is a dollar-denominated unit minted only against GNOT collateral.
// A position holds GNOT and WUSD debt. The debt is fixed at mint: v2 charges
// a one-time 1 percent minting fee and no annual interest (ledger O67). The
// oracle price is the only external input the solvency depends on, so every
// price-dependent entry point checks the feed before it calls.
//
// ATOMIC UNITS (no floats anywhere):
//   - WUSD amounts are micro-WUSD: 1 WUSD = 1e6 units.
//   - GNOT amounts are ugnot: 1 GNOT = 1e6 units.
//   - Prices are micro-USD per 1 GNOT, the waag oracle's scale.
//
// NUMBERS (O64, O67):
//   - Minimum collateral ratio 200 percent.
//   - Liquidation threshold 160 percent, 10 percent penalty, 50 percent close
//     factor.
//   - 1 percent minting fee, split 90/10 between the savings pool and the
//     reserve.
//   - Caps: 5,000 WUSD total debt, 1,000 WUSD per position.
//
// ADMIN (O68). All parameters are fixed at deploy. There is no parameter
// setter and no upgrade. One pause key can stop new risk only: mint, remove
// collateral and liquidation. Repay, repay-in-GNOT (with a fresh price), add
// collateral, deposit savings and withdraw savings stay open. The key cannot
// mint WUSD, move collateral or move the reserve.
//
// ALL MATH lives in cdpmath/v0 so it can be tested and cross-checked on its
// own. This realm owns only custody, state, guards and the token.
package bank

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// ---- Constants --------------------------------------------------------------

const (
	// Asset is the only collateral the bank accepts.
	Asset = "GNOT"

	// OraclePath is the live waag GNOT/USD oracle.
	OraclePath = "gno.land/r/g14xvxs5ml67ggynte5rpysnq9q5cv976lrxfnlh/waag/oracle/v1"

	// Token identity. WUSD keeps the v1 name so the product reads the same
	// across both chains.
	WUSDName     = "Waag Dollar"
	WUSDSymbol   = "WUSD"
	WUSDDecimals = 6
)

// ---- Events -----------------------------------------------------------------

const (
	DeployEvent            = "BankDeployed"
	PauseEvent             = "BankPause"
	MintEvent              = "BankMint"
	RepayEvent             = "BankRepay"
	RepayGnotEvent         = "BankRepayGNOT"
	CollateralAddedEvent   = "BankCollateralAdded"
	CollateralRemovedEvent = "BankCollateralRemoved"
	DepositEvent           = "BankDeposit"
	WithdrawEvent          = "BankWithdraw"
	LiquidateEvent         = "BankLiquidated"
	BadDebtEvent           = "BankBadDebt"
)

// ---- Position ---------------------------------------------------------------

// position is one borrower's book. The debt is a number, not an index share,
// because v2 has no interest accrual: the debt is fixed at mint. The fee is
// tracked apart from the principal so the render and the events can show what
// was charged; solvency always uses the sum.
type position struct {
	collateralUgnot        int64 // GNOT held at the realm, [0, cdpmath.MaxCollateralUgnot]
	debtPrincipalMicroWUSD int64 // WUSD minted to the borrower, [0, cdpmath.PerUserDebtCapMicroWUSD]
	debtFeeMicroWUSD       int64 // minting fee booked at mint, micro-WUSD
}

// debt returns the position's full debt: principal plus booked fee.
func (p *position) debt() int64 {
	return p.debtPrincipalMicroWUSD + p.debtFeeMicroWUSD
}

// ---- State ------------------------------------------------------------------

var (
	// Token is the WUSD GRC20 token, exported for readers. ledger is the only
	// mint and burn authority and is never exported.
	Token  *grc20.Token
	ledger *grc20.PrivateLedger

	// poolAddr is the realm address: custodian of all GNOT and of the pool and
	// reserve WUSD. An address is data, not authority.
	poolAddr address

	// positions maps address.String() to *position.
	positions avl.Tree

	// saverShares maps address.String() to int64 shares in the savings pool.
	saverShares avl.Tree

	totalCollateralUgnot int64
	totalDebtMicroWUSD   int64
	poolWusdMicro        int64
	totalShares          int64
	reserveWusdMicro     int64
	reserveGnotUgnot     int64
	badDebtMicroWUSD     int64

	pausedFlag bool
)

// ---- Init -------------------------------------------------------------------

// init runs exactly once, at realm deployment. There is no seed mint: every
// WUSD in existence after this block is backed by booked debt.
func init(cur realm) {
	// One token in this realm: id 0 cannot collide.
	Token, ledger = grc20.NewToken(WUSDName, WUSDSymbol, WUSDDecimals, 0, cur)
	poolAddr = cur.Address()
	grc20reg.Register(cross(cur), Token, "")

	chain.Emit(
		DeployEvent,
		"pool", poolAddr.String(),
		"admin", admin.String(),
		"oracle", OraclePath,
	)
}

// ---- Custody helpers --------------------------------------------------------

// checkErr turns a grc20 ledger error into a loud revert.
func checkErr(err error) {
	if err != nil {
		panic("bank v2: WUSD ledger refused the move: " + err.Error())
	}
}

// sendGNOT pays ugnot from the realm to `to`. A banker is built fresh here and
// never stored. Zero sends are a no-op.
func sendGNOT(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(poolAddr, to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// sentUGNOT reads the ugnot attached to the calling transaction. Anything else
// attached is refused, not guessed at.
func sentUGNOT() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("bank v2: send exactly one coin type with this call: ugnot")
	}
	amount := sent.AmountOf("ugnot")
	if amount <= 0 {
		panic("bank v2: sent coins are not ugnot (or not positive)")
	}
	return amount
}

// refuseSentCoins rejects native coins attached to a call that takes none,
// so a mistaken send reverts instead of becoming an orphaned donation.
func refuseSentCoins(op string) {
	if len(unsafe.OriginSend()) > 0 {
		panic("bank v2: " + op + " takes no coins")
	}
}

// ---- Position storage -------------------------------------------------------

func getPosition(who address) *position {
	p, ok := positions.Get(who.String()).(*position)
	if !ok {
		return nil
	}
	return p
}

func mustPosition(who address) *position {
	p := getPosition(who)
	if p == nil {
		p = &position{}
		positions.Set(who.String(), p)
	}
	return p
}

func setPosition(who address, p *position) {
	if p.collateralUgnot == 0 && p.debt() == 0 {
		positions.Remove(who.String())
		return
	}
	positions.Set(who.String(), p)
}
