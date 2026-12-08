// Package tusd is a TESTNET-ONLY stand-in for a dollar stablecoin, so the
// markets can be tried against "dollars" before any stablecoin exists on
// gno.land. User accounts can draw from the faucet once a day each, up to
// FaucetDailyCap draws a day in all. It has no value. Never deploy on
// mainnet.
package tusd

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	FaucetAmount   int64 = 10_000_000 // 10 TUSD (6 decimals)
	FaucetCooldown int64 = 86400      // one draw per address per 24 hours
	FaucetDailyCap int64 = 100        // draws per UTC day, all addresses together
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
	last   = avl.NewTree() // address -> last faucet time
	day    int64           // the UTC day (days since 1970) draws counts
	draws  int64           // draws paid on that day
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Test USD", "TUSD", 6, 0, cur)
	grc20reg.Register(cross(cur), Token, "")
}

// Faucet sends FaucetAmount to the caller. Only user accounts can draw (a
// realm could otherwise draw for many addresses in one transaction), each at
// most once per FaucetCooldown, and the faucet pays at most FaucetDailyCap
// draws per UTC day in all.
func Faucet(cur realm) {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("tusd: only user accounts can draw from the faucet")
	}
	caller := prev.Address()
	now := time.Now().Unix()
	if now < NextDraw(caller) {
		panic("tusd: one draw per address per 24 hours")
	}
	if DrawsLeftToday() <= 0 {
		panic("tusd: the faucet has paid all its draws for today; more at 00:00 UTC")
	}
	if d := now / 86400; d != day {
		day, draws = d, 0
	}
	draws++
	last.Set(caller.String(), now)
	if err := ledger.Mint(caller, FaucetAmount); err != nil {
		panic(err)
	}
}

// NextDraw is the time from which a may draw again (0 if it never drew).
func NextDraw(a address) int64 {
	if v := last.Get(a.String()); v != nil {
		return v.(int64) + FaucetCooldown
	}
	return 0
}

// DrawsLeftToday is how many more draws the faucet pays before 00:00 UTC.
func DrawsLeftToday() int64 {
	if time.Now().Unix()/86400 != day {
		return FaucetDailyCap
	}
	return FaucetDailyCap - draws
}

func BalanceOf(owner address) int64          { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }
func TotalSupply() int64                     { return Token.TotalSupply() }

func Transfer(cur realm, to address, amount int64) {
	if err := ledger.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	if err := ledger.CallerTeller().TransferFrom(0, cur, from, to, amount); err != nil {
		panic(err)
	}
}

func Render(path string) string { return Token.RenderHome() }
