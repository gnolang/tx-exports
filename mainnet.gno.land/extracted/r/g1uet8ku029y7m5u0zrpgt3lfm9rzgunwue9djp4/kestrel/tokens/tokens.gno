// Package tokens deploys canonical GRC20 testnet assets (kUSD, kBTC) with a
// built-in faucet so traders, market makers, and judges can immediately trade
// on Kestrel CLOB on onyx-1 testnet.
package tokens

import (
	"strconv"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	FaucetKUSDAmount int64 = 10_000_000_000 // 10,000.000000 kUSD
	FaucetKBTCAmount int64 = 1_000_000      // 1.000000 kBTC
)

var (
	nextTokenID seqid.ID

	kusdToken  *grc20.Token
	kusdLedger *grc20.PrivateLedger

	kbtcToken  *grc20.Token
	kbtcLedger *grc20.PrivateLedger
)

func init(cur realm) {
	kusdToken, kusdLedger = grc20.NewToken("Kestrel USD", "kUSD", 6, nextTokenID.Next(), cur)
	kbtcToken, kbtcLedger = grc20.NewToken("Kestrel BTC", "kBTC", 6, nextTokenID.Next(), cur)
}

// KUSDToken returns the canonical kUSD Token so external realms can bind a RealmTeller(0, cur).
func KUSDToken() *grc20.Token {
	return kusdToken
}

// KBTCToken returns the canonical kBTC Token so external realms can bind a RealmTeller(0, cur).
func KBTCToken() *grc20.Token {
	return kbtcToken
}

// BalanceOf returns the balance of addr for the given symbol ("kUSD" or "kBTC").
func BalanceOf(symbol string, addr address) int64 {
	tok := tokenBySymbol(symbol)
	return tok.BalanceOf(addr)
}

// Allowance returns the approved allowance of owner -> spender for symbol.
func Allowance(symbol string, owner, spender address) int64 {
	tok := tokenBySymbol(symbol)
	return tok.Allowance(owner, spender)
}

// Faucet mints testnet kUSD or kBTC to the caller so anyone can test Kestrel immediately.
func Faucet(cur realm, symbol string) int64 {
	caller := cur.Previous().Address()
	switch symbol {
	case "kUSD":
		if err := kusdLedger.Mint(caller, FaucetKUSDAmount); err != nil {
			panic(err)
		}
		return FaucetKUSDAmount
	case "kBTC":
		if err := kbtcLedger.Mint(caller, FaucetKBTCAmount); err != nil {
			panic(err)
		}
		return FaucetKBTCAmount
	default:
		panic("tokens: unknown symbol (use kUSD or kBTC)")
	}
}

// Approve approves spender to transfer up to amount of symbol on behalf of caller.
func Approve(cur realm, symbol string, spender address, amount int64) {
	caller := cur.Previous().Address()
	led := ledgerBySymbol(symbol)
	if err := led.Approve(caller, spender, amount); err != nil {
		panic(err)
	}
}

// Transfer transfers amount of symbol from caller to recipient.
func Transfer(cur realm, symbol string, to address, amount int64) {
	caller := cur.Previous().Address()
	led := ledgerBySymbol(symbol)
	if err := led.Transfer(caller, to, amount); err != nil {
		panic(err)
	}
}

// Render renders a live gnoweb token overview and supply table.
func Render(_ string) string {
	out := "# Kestrel Settlement Assets (GRC20)\n\n"
	out += "Canonical `gno.land/p/nt/grc20/v0` assets powering Kestrel CLOB markets on Gno.land.\n\n"
	out += "| Symbol | Name | Decimals | Total Supply | Mint Amount |\n"
	out += "| :--- | :--- | :---: | :---: | :---: |\n"
	out += "| **kUSD** | Kestrel USD | 6 | " + tickmath.FormatFixed(kusdToken.TotalSupply(), tickmath.PriceScale, 2) + " | 10,000 kUSD |\n"
	out += "| **kBTC** | Kestrel BTC | 6 | " + tickmath.FormatFixed(kbtcToken.TotalSupply(), tickmath.PriceScale, 4) + " | 1.0000 kBTC |\n\n"
	out += "### Quick Mint (`gnokey`)\n"
	out += "```bash\n"
	out += "gnokey maketx call -pkgpath gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tokens -func Faucet -args kUSD ...\n"
	out += "gnokey maketx call -pkgpath gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tokens -func Faucet -args kBTC ...\n"
	out += "```\n"
	out += "Known kUSD holders: " + strconv.Itoa(kusdToken.KnownAccounts()) + " | Known kBTC holders: " + strconv.Itoa(kbtcToken.KnownAccounts()) + "\n"
	return out
}

func tokenBySymbol(symbol string) *grc20.Token {
	switch symbol {
	case "kUSD":
		return kusdToken
	case "kBTC":
		return kbtcToken
	default:
		panic("tokens: unknown symbol: " + symbol)
	}
}

func ledgerBySymbol(symbol string) *grc20.PrivateLedger {
	switch symbol {
	case "kUSD":
		return kusdLedger
	case "kBTC":
		return kbtcLedger
	default:
		panic("tokens: unknown symbol: " + symbol)
	}
}
