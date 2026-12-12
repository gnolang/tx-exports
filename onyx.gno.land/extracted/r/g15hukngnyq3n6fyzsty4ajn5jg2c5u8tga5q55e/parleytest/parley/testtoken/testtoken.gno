// Package testtoken is a token with no value, for trying out Parley swaps on
// a testnet. Anyone can take some from the faucet.
//
// It is a standard GRC20 token, registered in the chain's token registry, so
// Parley handles it exactly as it would handle any other registered token.
package testtoken

import (
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	// FaucetAmount is what one call to Faucet gives: 1,000 tokens. The token
	// has 6 decimals, like GNOT.
	FaucetAmount int64 = 1000000000
	// MaxFromFaucet is the most one address can hold and still use the faucet.
	MaxFromFaucet int64 = 100 * FaucetAmount
)

var (
	Token *grc20.Token
	adm   *grc20.PrivateLedger
	// key is the name the token registry knows this token by.
	key string
)

func init(cur realm) {
	// This realm only ever creates this one token, so id 0 cannot collide.
	Token, adm = grc20.NewToken("Parley Test Token", "PTT", 6, 0, cur)
	key = grc20reg.Register(cross(cur), Token, "")
}

func refuseCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("this call takes no coins")
	}
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

// Key returns the name the token registry knows this token by. It is what a
// Parley swap request names.
func Key() string { return key }

// Faucet gives the caller FaucetAmount test tokens.
func Faucet(cur realm) {
	refuseCoins()
	caller := cur.Previous().Address()
	if Token.BalanceOf(caller) > MaxFromFaucet-FaucetAmount {
		panic("you already hold plenty of test tokens")
	}
	checkErr(adm.Mint(caller, FaucetAmount))
}

// Transfer moves the caller's tokens to someone else.
func Transfer(cur realm, to address, amount int64) {
	refuseCoins()
	checkErr(adm.CallerTeller().Transfer(0, cur, to, amount))
}

// Approve lets spender take up to amount of the caller's tokens. A swap on
// Parley starts with this: the caller approves Parley's address.
func Approve(cur realm, spender address, amount int64) {
	refuseCoins()
	checkErr(adm.CallerTeller().Approve(0, cur, spender, amount))
}

// TransferFrom moves tokens that from has approved the caller to take.
func TransferFrom(cur realm, from, to address, amount int64) {
	refuseCoins()
	checkErr(adm.CallerTeller().TransferFrom(0, cur, from, to, amount))
}

func TotalSupply() int64                     { return Token.TotalSupply() }
func BalanceOf(owner address) int64          { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }

// Render shows the token, or one balance at "balance/<address>".
func Render(path string) string {
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "balance" {
		owner := address(parts[1])
		if !owner.IsValid() {
			return "That is not an address.\n"
		}
		return units(Token.BalanceOf(owner)) + " PTT\n"
	}
	return "# Parley Test Token (PTT)\n\n" +
		"A token with no value, for trying out Parley swaps on a testnet.\n\n" +
		"- Call `Faucet` to get 1,000 PTT.\n" +
		"- Registry name: `" + key + "`\n" +
		"- Total supply: " + units(Token.TotalSupply()) + " PTT\n"
}

// units writes an amount in whole tokens, such as 1500000 as "1.5".
func units(n int64) string {
	whole := n / 1000000
	frac := n % 1000000
	out := itoa(whole)
	if frac == 0 {
		return out
	}
	f := itoa(frac + 1000000)[1:]
	return out + "." + strings.TrimRight(f, "0")
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	var b []byte
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}
