package vitadesk7

import "gno.land/p/nt/grc20/v0"

// tUSD is the test-USD collateral token. 6 decimals, so one tUSD unit is
// 1_000000 and token amounts line up 1:1 with micro-USD price quotes.
var (
	usd       *grc20.Token
	usdLedger *grc20.PrivateLedger
	usdTeller grc20.Teller
)

func initUSD(cur realm) {
	usd, usdLedger = grc20.NewToken("Test USD", "tUSD", 6, nextTokID.Next(), cur)
	usdTeller = usdLedger.CallerTeller()
}

// FaucetUSD mints 10,000 tUSD to the caller. Open faucet — demo only.
func FaucetUSD(cur realm) {
	caller := cur.Previous().Address()
	if err := usdLedger.Mint(caller, 10_000_000000); err != nil {
		panic(err.Error())
	}
}

// TransferUSD moves the caller's tUSD (standard GRC20 transfer).
func TransferUSD(cur realm, to address, amount int64) {
	if err := usdTeller.Transfer(0, cur, to, amount); err != nil {
		panic(err.Error())
	}
}

// ApproveUSD lets a spender move the caller's tUSD.
func ApproveUSD(cur realm, spender address, amount int64) {
	if err := usdTeller.Approve(0, cur, spender, amount); err != nil {
		panic(err.Error())
	}
}

func BalanceUSD(owner address) int64   { return usd.BalanceOf(owner) }
func TotalSupplyUSD() int64            { return usd.TotalSupply() }
func AllowanceUSD(o, s address) int64  { return usd.Allowance(o, s) }
