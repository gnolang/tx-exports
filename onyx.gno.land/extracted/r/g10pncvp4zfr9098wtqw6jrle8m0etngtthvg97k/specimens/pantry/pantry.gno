// Package pantry is TAVERN, the demo token for Taster. It has no value.
//
// TAVERN exists so the Taster specimens (honestbar, sleight, backroom) can
// move something real on Onyx without anyone risking anything. Anyone can
// take up to 100 TAVERN a day from the faucet.
package pantry

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/menu"
	"gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom"
)

const (
	// DailyCap is the most TAVERN one address can take from the faucet per day.
	DailyCap int64 = 100
	// Drip is how much TAVERN one Faucet call gives.
	Drip int64 = 10
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller

	// claims maps "<address>" to the day index and amount claimed that day.
	claims avl.Tree

	pantryMenu = menu.New("gno.land/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/specimens/pantry", "1").
			Dish("Faucet").Note("Gives you 10 TAVERN, at most 100 a day. TAVERN has no value.").Done().
			Dish("Transfer").Note("Sends your TAVERN to an address.").Done().
			Dish("Approve").Note("Lets a realm or address spend up to an amount of your TAVERN.").Done().
			Dish("TransferFrom").Note("Moves TAVERN from an owner who approved the caller.").Done().
			Build()
)

type claim struct {
	day    int64
	amount int64
}

func init(cur realm) {
	Token, ledger = grc20.NewToken("Tavern demo token", "TAVERN", 0, 0, cur)
	teller = ledger.CallerTeller()
}

// Faucet gives the caller Drip TAVERN, up to DailyCap per address per day.
func Faucet(cur realm) {
	caller := cur.Previous().Address()
	key := caller.String()
	today := time.Now().Unix() / 86400

	c := claim{day: today}
	if v := claims.Get(key); v != nil && v.(claim).day == today {
		c = v.(claim)
	}
	if c.amount+Drip > DailyCap {
		panic(ufmt.Sprintf("faucet: %s already took %d TAVERN today; the cap is %d", key, c.amount, DailyCap))
	}
	c.amount += Drip
	claims.Set(key, c)
	checkErr(ledger.Mint(caller, Drip))
}

// ClaimedToday returns how much TAVERN addr has taken from the faucet today.
func ClaimedToday(addr address) int64 {
	v := claims.Get(addr.String())
	if v == nil || v.(claim).day != time.Now().Unix()/86400 {
		return 0
	}
	return v.(claim).amount
}

func Transfer(cur realm, to address, amount int64) {
	checkErr(teller.Transfer(0, cur, to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	checkErr(teller.Approve(0, cur, spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	checkErr(teller.TransferFrom(0, cur, from, to, amount))
}

func BalanceOf(owner address) int64          { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }
func TotalSupply() int64                     { return Token.TotalSupply() }

// Menu returns this realm's declared effects, for Taster and anyone else.
func Menu() string { return pantryMenu.String() }

// PublishMenu lists this realm's menu in the Tasting Room. Anyone may call it.
func PublishMenu(cur realm) { tastingroom.Register(cross(cur), Menu()) }

func Render(path string) string {
	if strings.HasPrefix(path, "balance/") {
		addr := address(strings.TrimPrefix(path, "balance/"))
		return strconv.FormatInt(Token.BalanceOf(addr), 10) + " TAVERN\n"
	}
	return "# Pantry · TAVERN\n\n" +
		"**Demo token for Taster. No value.**\n\n" +
		"Take 10 TAVERN with `Faucet`, up to 100 a day. The specimens " +
		"`honestbar` and `sleight` charge in TAVERN so a tasting can move " +
		"something real without risking anything.\n\n" +
		"Supply: " + strconv.FormatInt(Token.TotalSupply(), 10) + " TAVERN · " +
		"holders: " + strconv.Itoa(Token.KnownAccounts()) + "\n\n" +
		"## Menu\n\n" + pantryMenu.Render()
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:44:07Z
