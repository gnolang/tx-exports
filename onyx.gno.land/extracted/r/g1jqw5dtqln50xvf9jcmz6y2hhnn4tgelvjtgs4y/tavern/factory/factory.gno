// Package factory is the tavern's "launch a market" realm: anyone can
// launch a GRC20 token here, the initial supply is minted to the
// launcher, and the token is registered in the on-chain GRC20 registry
// (grc20reg) so other realms (the AMM) and frontends can find and move
// it by its registry key.
package factory

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/nt/grc20reg/v0"
)

const maxDecimals = 9

var (
	instances   avl.Tree // symbol -> *instance
	nextTokenID seqid.ID
)

type instance struct {
	token       *grc20.Token
	ledger      *grc20.PrivateLedger
	creator     address
	registryKey string
	createdAt   int64 // unix seconds
}

// LaunchToken creates a new GRC20 token, mints initialSupply to the
// caller, registers it in grc20reg, and returns the registry key
// (e.g. "gno.land/r/<deployer>/tavern/factory.MEAD"). Decimals are
// capped at maxDecimals so AMM int64 math stays safe.
func LaunchToken(cur realm, name, symbol string, decimals int, initialSupply int64) string {
	if decimals < 0 || decimals > maxDecimals {
		panic("factory: decimals must be 0..9 (6 recommended)")
	}
	if initialSupply < 0 {
		panic("factory: initialSupply must not be negative")
	}
	if instances.Has(symbol) {
		panic("factory: symbol already launched in this tavern")
	}
	caller := cur.Previous().Address()
	token, ledger := grc20.NewToken(name, symbol, decimals, nextTokenID.Next(), cur)
	if initialSupply > 0 {
		if err := ledger.Mint(caller, initialSupply); err != nil {
			panic(err.Error())
		}
	}
	key := grc20reg.Register(cross(cur), token, symbol)
	instances.Set(symbol, &instance{
		token:       token,
		ledger:      ledger,
		creator:     caller,
		registryKey: key,
		createdAt:   time.Now().Unix(),
	})
	return key
}

// TokenCount returns how many tokens have been launched.
func TokenCount() int { return instances.Size() }

// RegistryKey returns the grc20reg key for a launched symbol.
func RegistryKey(symbol string) string { return mustGet(symbol).registryKey }

// CreatorOf returns who launched a symbol.
func CreatorOf(symbol string) address { return mustGet(symbol).creator }

// TotalSupply returns a launched token's total supply.
func TotalSupply(symbol string) int64 {
	return mustGet(symbol).token.ReadonlyTeller().TotalSupply()
}

// BalanceOf returns owner's balance of a launched token.
func BalanceOf(symbol string, owner address) int64 {
	return mustGet(symbol).token.ReadonlyTeller().BalanceOf(owner)
}

// Allowance returns spender's allowance over owner's launched token.
func Allowance(symbol string, owner, spender address) int64 {
	return mustGet(symbol).token.ReadonlyTeller().Allowance(owner, spender)
}

// Transfer moves the caller's launched tokens to `to`.
func Transfer(cur realm, symbol string, to address, amount int64) {
	inst := mustGet(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).Transfer(0, cur, to, amount))
}

// Approve lets spender draw up to amount of the caller's launched
// tokens. This is how a user authorizes the AMM realm to pull funds.
func Approve(cur realm, symbol string, spender address, amount int64) {
	inst := mustGet(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).Approve(0, cur, spender, amount))
}

// TransferFrom moves launched tokens using the caller's allowance.
func TransferFrom(cur realm, symbol string, from, to address, amount int64) {
	inst := mustGet(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).TransferFrom(0, cur, from, to, amount))
}

// Render is the realm's public gnoweb page: every token launched here.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Tavern Factory\n\n")
	b.WriteString("Launch a token, then open its market in the tavern AMM.\n\n")
	b.WriteString("Tokens launched: " + strconv.Itoa(instances.Size()) + "\n\n")
	instances.Iterate("", "", func(key string, value any) bool {
		inst := value.(*instance)
		b.WriteString("- **" + inst.token.GetName() + "** ($" + inst.token.GetSymbol() + ")")
		b.WriteString(" decimals " + strconv.Itoa(inst.token.GetDecimals()))
		b.WriteString(", supply " + strconv.FormatInt(inst.token.TotalSupply(), 10))
		b.WriteString(", creator " + string(inst.creator))
		b.WriteString(", registry key `" + inst.registryKey + "`\n")
		return false
	})
	return b.String()
}

func mustGet(symbol string) *instance {
	v := instances.Get(symbol)
	if v == nil {
		panic("factory: unknown symbol " + symbol)
	}
	return v.(*instance)
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
