// vpts is the pool token. Registration has to happen inside this realm:
// grc20reg accepts a token only from the realm that created it.
// The already deployed sampletoken realm cannot be edited to add that call.
package vpts

import (
	"chain"
	"errors"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	ErrUnauthorized = errors.New("unauthorized")
	ErrSupplyCap    = errors.New("supply cap exceeded")
	ErrOverflow     = errors.New("supply overflow")

	Token         *grc20.Token
	privateLedger *grc20.PrivateLedger
	userTeller    grc20.Teller
	owner         address = "g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54"
	mintAuthority address = "g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54"
	mintOpen      bool    = true
	maxSupply     int64   = 100_000_000
)

func init(cur realm) {
	Token, privateLedger = grc20.NewToken("VELPORT", "VPTS", 6, 0, cur)
	userTeller = privateLedger.CallerTeller()
	if err := privateLedger.Mint(owner, 10_000_000); err != nil {
		panic(err)
	}
	grc20reg.Register(cross(cur), Token, "")
}

func GetSymbol() string            { return Token.GetSymbol() }
func GetDecimals() int             { return Token.GetDecimals() }
func TotalSupply() int64           { return Token.TotalSupply() }
func BalanceOf(addr address) int64 { return Token.BalanceOf(addr) }

func Transfer(cur realm, to address, amount int64) {
	if amount < 0 {
		panic(errors.New("invalid amount"))
	}
	if err := userTeller.Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	if amount < 0 {
		panic(errors.New("invalid amount"))
	}
	if err := userTeller.Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

func Mint(cur realm, to address, amount int64) {
	caller := cur.Previous().Address()
	if !mintOpen || caller != mintAuthority {
		panic(ErrUnauthorized)
	}
	if amount < 0 {
		panic(errors.New("invalid amount"))
	}
	supply := Token.TotalSupply()
	if amount > 0 && supply > (1<<63-1)-amount {
		panic(ErrOverflow)
	}
	if maxSupply >= 0 && supply+amount > maxSupply {
		panic(ErrSupplyCap)
	}
	if err := privateLedger.Mint(to, amount); err != nil {
		panic(err)
	}
	chain.Emit("MintAuthorityUsed", "to", to.String())
}

func Render(path string) string {
	if path == "" {
		return Token.RenderHome()
	}
	return Token.RenderHome()
}
