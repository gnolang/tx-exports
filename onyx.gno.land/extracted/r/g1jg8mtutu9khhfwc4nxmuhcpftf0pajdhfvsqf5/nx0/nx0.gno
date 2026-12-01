package nx0

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

const Path = "gno.land/r/g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5/nx0"
const Name = "testcoin"

var (
	Denom  = chain.CoinDenom(Path, Name)
	home   address
	burned int64
)

func init(cur realm) { home = cur.Address() }

func Home() address { return home }
func DenomStr() string { return Denom }
func Burned() int64 { return burned }
func HomeBalance() int64 { return banker.NewReadonlyBanker().GetCoin(home, Denom) }

// Mint issues testcoin to any address (test-only, permissionless).
func Mint(cur realm, to address, amount int64) int64 {
	banker.NewBanker(banker.BankerTypeRealmIssue, cur).IssueCoin(to, Denom, amount)
	return amount
}

// BurnHome removes `amount` of the denom read from the ORIGIN SEND ENVELOPE
// from this realm's own address. This mimics nativeify.Unwrap's RemoveCoin(home)
// without the recipient check.
func BurnHome(cur realm) int64 {
	amount := unsafe.OriginSend().AmountOf(Denom)
	if amount <= 0 {
		panic("attach coins with -send")
	}
	banker.NewBanker(banker.BankerTypeRealmIssue, cur).RemoveCoin(home, Denom, amount)
	burned += amount
	return amount
}

func Render(path string) string { return "nx0 testcoin" }
