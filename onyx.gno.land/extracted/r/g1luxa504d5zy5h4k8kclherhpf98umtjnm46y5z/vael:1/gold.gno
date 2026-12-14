package vael

import (
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Gold is the kingdom's coin: a GRC20 (play money, never sold). Everyone
// draws it from the Mint, once a day.
const (
	FirstGold  = 1000 // the first visit to the Mint
	DailyGold  = 500  // every visit after that
	ClaimEvery = 20 * time.Hour
	// BurnPct of every entry, toll and edge is melted down: Gold leaves the
	// kingdom as it is spent, so the Mint can keep paying.
	BurnPct = 10
	// BankStart is what the Library's bank opens with.
	BankStart = 100_000
)

var (
	token     *grc20.Token
	ledger    *grc20.PrivateLedger
	lastClaim = avl.NewTree() // address -> unix seconds of the last visit to the Mint
	self      address         // this realm: it holds the pot, the bank and open stakes
)

func init(cur realm) {
	self = cur.Address()
	token, ledger = grc20.NewToken("Vael Gold", "GOLD", 0, 0, cur)
	must(ledger.Mint(self, BankStart))
	bank = BankStart
	grc20reg.Register(cross(cur), token, "")
	openSeason(1, time.Now())
}

// Claim draws Gold from the Mint: FirstGold the first time, then DailyGold
// once every ClaimEvery. Returns the amount.
func Claim(cur realm) int64 {
	who := caller(cur)
	now := time.Now()
	amount := int64(FirstGold)
	if v, ok := get(lastClaim, who.String()); ok {
		next := time.Unix(v.(int64), 0).Add(ClaimEvery)
		if now.Before(next) {
			panic("the Mint is shut to you until " + next.UTC().Format(time.RFC3339))
		}
		amount = DailyGold
	}
	lastClaim.Set(who.String(), now.Unix())
	must(ledger.Mint(who, amount))
	emit("Minted", "player", who.String(), "amount", itoa64(amount))
	tell(nameOf(who) + " drew " + itoa64(amount) + " Gold from the Mint")
	return amount
}

// NextClaim is when who may next visit the Mint (unix seconds; 0: now).
func NextClaim(who address) int64 {
	v, ok := get(lastClaim, who.String())
	if !ok {
		return 0
	}
	return time.Unix(v.(int64), 0).Add(ClaimEvery).Unix()
}

// The GRC20 face of Gold.

func Name() string                { return token.GetName() }
func Symbol() string              { return token.GetSymbol() }
func Decimals() int               { return token.GetDecimals() }
func TotalSupply() int64          { return token.TotalSupply() }
func BalanceOf(who address) int64 { return token.BalanceOf(who) }
func Allowance(owner, spender address) int64 {
	return token.Allowance(owner, spender)
}

func Transfer(cur realm, to address, amount int64) {
	must(ledger.Transfer(cur.Previous().Address(), to, amount))
}

func Approve(cur realm, spender address, amount int64) {
	must(ledger.Approve(cur.Previous().Address(), spender, amount))
}

func TransferFrom(cur realm, from, to address, amount int64) {
	must(ledger.TransferFrom(from, cur.Previous().Address(), to, amount))
}

// take moves amount from who into the kingdom, melts BurnPct of it and returns
// what is left to spend.
func take(who address, amount int64) int64 {
	if amount <= 0 {
		return 0
	}
	must(ledger.Transfer(who, self, amount))
	burn := amount * BurnPct / 100
	if burn > 0 {
		must(ledger.Burn(self, burn))
	}
	return amount - burn
}

// pay sends amount of the kingdom's Gold to who.
func pay(who address, amount int64) {
	if amount > 0 {
		must(ledger.Transfer(self, who, amount))
	}
}
