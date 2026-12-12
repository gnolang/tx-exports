// Package closeline is binary options without the broker, on Gno.land.
//
// A ticket asks one question about a real price: "Will Bitcoin be at or above
// $95,000 on Friday at 4 PM New York time?" A YES ticket pays $1 if yes, a NO ticket
// pays $1 if no, in Closeline test dollars (CUSD). Tickets trade against a pm-AMM pool
// held by this realm, so every winning ticket is backed by a dollar the realm holds.
//
// Two kinds of market:
//
//   - "above" markets: does the asset's average price over the settlement window
//     end at or above a level? Protect (insurance against a drop), Big move and
//     Stays calm are bundles of these tickets bought in one transaction.
//   - "vol" markets: is the asset's realized volatility over a period at or above
//     a strike? A bet on how much the price moves, not which way.
//
// Settlement runs here, in public: anyone can call Settle once a market's window has
// closed. The realm reads the prices the reporter posted to the price log
// (r/.../feed), applies the published rule and pays every holder in the same
// transaction. It also stores a receipt with every price used and a SHA-256
// fingerprint of it. No key decides a result.
package closeline2

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Admin can mint house money, mark house wallets and pause trading. It cannot
// change a price, a result or anyone's tickets.
const Admin address = "g1cme0uz73ppf59x8ndfzys94z4aqg5fv20j7lc7"

const (
	One             = 1_000_000 // one test dollar, and one ticket, in units
	FeeBps          = 200       // 2% on the dollar side of every trade
	MinTrade        = 10_000    // $0.01
	MinSeed         = 10 * One  // smallest starting pool
	FaucetAmount    = 100 * One // what the faucet gives
	FaucetBelow     = 25 * One  // only when the balance is under this
	FaucetEverySecs = 3600      // once an hour per address
	RuleVersion     = 4
)

var (
	Token  *grc20.Token
	ledger *grc20.PrivateLedger
	teller grc20.Teller

	house       = avl.NewTree() // address -> true: wallets left out of the leaderboard
	lastFaucet  = avl.NewTree() // address -> unix time
	paused      bool
	selfAddress address
)

func init(cur realm) {
	Token, ledger = grc20.NewToken("Closeline test dollar", "CUSD", 6, 0, cur)
	teller = ledger.CallerTeller()
	selfAddress = cur.Address()
	house.Set(Admin.String(), true)
}

func now() int64 { return time.Now().Unix() }

func caller(cur realm) address { return cur.Previous().Address() }

func assertAdmin(cur realm) {
	if caller(cur) != Admin {
		panic("closeline: only the admin can do this")
	}
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}

// ---- the test dollar ----

// BalanceOf is an address's test dollar balance, in units (1_000_000 = $1).
func BalanceOf(owner address) int64 { return Token.BalanceOf(owner) }

// TotalSupply of test dollars.
func TotalSupply() int64 { return Token.TotalSupply() }

// Transfer sends test dollars.
func Transfer(cur realm, to address, amount int64) {
	check(teller.Transfer(0, cur, to, amount))
}

// Faucet gives $100 of test dollars, once an hour, to an address holding under $25.
func Faucet(cur realm) int64 {
	who := caller(cur)
	if BalanceOf(who) >= FaucetBelow {
		panic("closeline: you already have test dollars")
	}
	if v, ok := lastFaucet.Get(who.String()).(int64); ok && now() < v+FaucetEverySecs {
		panic(ufmt.Sprintf("closeline: the faucet is once an hour; try again in %d minutes", (v+FaucetEverySecs-now())/60+1))
	}
	lastFaucet.Set(who.String(), now())
	check(ledger.Mint(who, FaucetAmount))
	chain.Emit("Faucet", "to", who.String(), "amount", strconv.FormatInt(FaucetAmount, 10))
	return FaucetAmount
}

// ---- admin ----

// MintHouse creates test dollars for a house wallet (the bot that opens markets).
func MintHouse(cur realm, to address, amount int64) {
	assertAdmin(cur)
	if !IsHouse(to) {
		panic("closeline: mint only to house wallets")
	}
	check(ledger.Mint(to, amount))
}

// SetHouse marks a wallet as the house's, which keeps it off the leaderboard.
func SetHouse(cur realm, addr address, isHouse bool) {
	assertAdmin(cur)
	if isHouse {
		house.Set(addr.String(), true)
	} else {
		house.Remove(addr.String())
	}
}

// IsHouse reports whether a wallet is the house's.
func IsHouse(addr address) bool { return house.Has(addr.String()) }

// SetPaused stops (or restarts) opening and trading. Settlement always works.
func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
}

func assertOpen() {
	if paused {
		panic("closeline: trading is paused")
	}
}

// pay moves test dollars from the realm to an address.
func pay(to address, amount int64) {
	if amount > 0 {
		check(ledger.Transfer(selfAddress, to, amount))
	}
}

// collect moves test dollars from an address to the realm.
func collect(from address, amount int64) {
	if amount <= 0 {
		return
	}
	if BalanceOf(from) < amount {
		panic(ufmt.Sprintf("closeline: not enough test dollars (have $%s, need $%s)", Dollars(BalanceOf(from)), Dollars(amount)))
	}
	check(ledger.Transfer(from, selfAddress, amount))
}

// Dollars prints units as dollars with two decimals.
func Dollars(units int64) string {
	neg := units < 0
	if neg {
		units = -units
	}
	cents := (units + 5_000) / 10_000
	s := strconv.FormatInt(cents/100, 10) + "." + pad2(cents%100)
	if neg {
		return "-" + s
	}
	return s
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}
