// Sample GRC20 used to prove mint, transfer, and supply rules under gno test.
// The module path and mint authority are the funded Onyx account g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54.
package sampletoken

import (
	"chain"
	"errors"

	"gno.land/p/nt/grc20/v0"
)

var (
	ErrUnauthorized = errors.New("unauthorized")
	ErrSupplyCap    = errors.New("supply cap exceeded")
	ErrOverflow     = errors.New("supply overflow")
	ErrNotBurnable  = errors.New("burning is disabled")

	Token         *grc20.Token
	privateLedger *grc20.PrivateLedger
	userTeller    grc20.Teller
	owner         address = "g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54"
	mintAuthority address = "g1wsvjgk5q9le7hmu6pfncde0x3ps9z5ssuxca54"
	mintOpen      bool    = true
	maxSupply     int64   = 1_000_000
	burnable      bool    = true
)

func init(cur realm) {
	Token, privateLedger = grc20.NewToken("VELPORT Sample", "VPTS", 6, 0, cur)
	userTeller = privateLedger.CallerTeller()
	if err := privateLedger.Mint(owner, 1_000); err != nil {
		panic(err)
	}
}

func GetName() string                 { return Token.GetName() }
func GetSymbol() string               { return Token.GetSymbol() }
func GetDecimals() int                { return Token.GetDecimals() }
func TotalSupply() int64              { return Token.TotalSupply() }
func BalanceOf(addr address) int64    { return Token.BalanceOf(addr) }
func Allowance(ownerAddr, spender address) int64 {
	return Token.Allowance(ownerAddr, spender)
}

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

func Burn(cur realm, amount int64) {
	if !burnable {
		panic(ErrNotBurnable)
	}
	if amount < 0 {
		panic(errors.New("invalid amount"))
	}
	caller := cur.Previous().Address()
	if err := privateLedger.Burn(caller, amount); err != nil {
		panic(err)
	}
}

func Render(path string) string {
	if path == "" {
		return Token.RenderHome()
	}
	return Token.RenderHome()
}
