// Package tab is TAB, the demo token for Tavern Darts (PRD §8.2).
//
// A standard GRC20 on gno.land/p/nt/grc20/v0, with the usual wugnot/foo20 entry points, plus
// a faucet: 100 TAB per address per day, so anyone can try the demo. It has no admin and no
// other way to mint. TAB has no value.
package tab

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Decimals       = 6
	Unit           = int64(1000000) // 1 TAB in base units
	FaucetAmount   = 100 * Unit
	FaucetCooldown = int64(24 * 60 * 60) // seconds between claims per address
)

var (
	token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller
	claims = avl.NewTree() // address -> unix time of the last faucet claim
)

func init(cur realm) {
	// This realm only ever creates this one token, so id 0 cannot collide.
	token, ledger = grc20.NewToken("Tavern TAB", "TAB", Decimals, 0, cur)
	teller = ledger.CallerTeller()
	grc20reg.Register(cross(cur), token, "")
}

func TotalSupply() int64                     { return teller.TotalSupply() }
func BalanceOf(owner address) int64          { return teller.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return teller.Allowance(owner, spender) }
func Symbol() string                         { return token.GetSymbol() }
func TokenID() string                        { return token.ID() }

// Transfer moves amount from the caller to `to`.
func Transfer(cur realm, to address, amount int64) {
	checkErr(teller.Transfer(0, cur, to, amount))
}

// Approve lets spender move up to amount of the caller's TAB. Approve(spender, 0) revokes.
func Approve(cur realm, spender address, amount int64) {
	checkErr(teller.Approve(0, cur, spender, amount))
}

// TransferFrom moves amount from `from` to `to`, using the caller's allowance from `from`.
func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(teller.TransferFrom(0, cur, from, to, amount))
}

// Faucet gives the caller FaucetAmount, once per FaucetCooldown.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if v := claims.Get(caller.String()); v != nil {
		if wait := waitFor(v.(int64), now); wait > 0 {
			panic("tab: the faucet gives 100 TAB a day; try again in " + hours(wait))
		}
	}
	checkErr(ledger.Mint(caller, FaucetAmount))
	claims.Set(caller.String(), now)
}

// NextFaucet is when addr can next use the faucet, as unix seconds (0 = now).
func NextFaucet(addr address) int64 {
	v := claims.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64) + FaucetCooldown
}

// waitFor is how many seconds remain before an address that claimed at `last` can claim
// again at `now`.
func waitFor(last, now int64) int64 {
	next := last + FaucetCooldown
	if now >= next {
		return 0
	}
	return next - now
}

func hours(seconds int64) string {
	h := (seconds + 3599) / 3600
	if h == 1 {
		return "1 hour"
	}
	return strconv.FormatInt(h, 10) + " hours"
}

// Format renders base units as TAB, e.g. 1500000 -> "1.5".
func Format(amount int64) string {
	sign := ""
	if amount < 0 {
		sign = "-"
		amount = -amount
	}
	whole := strconv.FormatInt(amount/Unit, 10)
	frac := strconv.FormatInt(amount%Unit, 10)
	if amount%Unit == 0 {
		return sign + whole
	}
	frac = strings.Repeat("0", Decimals-len(frac)) + frac
	return sign + whole + "." + strings.TrimRight(frac, "0")
}

// Render: "" for the token page, "balance/<address>" for one balance.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return token.RenderHome() + "\n\n" +
			"TAB is the demo token for Tavern Darts. It has no value. " +
			"Call `Faucet` for 100 TAB a day.\n"
	case len(parts) == 2 && parts[0] == "balance":
		return Format(BalanceOf(address(parts[1]))) + " TAB\n"
	}
	return "404\n"
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
