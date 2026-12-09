// Package mxstocks is the demo-token realm of MaxxBaskets: seven mock
// stock GRC20 tokens (mAAPL ... mTSLA), each with 6 decimals, minted only
// through a per-caller faucet, and registered in the GRC20 registry so
// other realms — the baskets vault — can resolve and pull them by key.
//
// SECURITY: mock tokens for a testnet demo. No value, no claims, not
// audited. The faucet has no payment and no global cap; the only brake is
// a per-(caller, symbol) cooldown of FaucetCooldown blocks.
package mxstocks

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/fqname/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// BasketsPath is the package path of the baskets vault realm, the main
// consumer of these tokens; shown in the how-to so users approve the right
// spender. The g1l0l20c08prslvewmhqe6ngmyvdndu37e6akkp6 placeholder is replaced at deploy time.
const BasketsPath = "gno.land/r/g1l0l20c08prslvewmhqe6ngmyvdndu37e6akkp6/baskets"

// TokenDecimals is the decimals of every mxstocks token.
const TokenDecimals = 6

// Faucet parameters: FaucetAmount raw units per claim, at most one claim
// per FaucetCooldown blocks per (caller, symbol).
const (
	FaucetAmount   int64 = 1_000 * 1_000_000 // 1,000.000000 tokens
	FaucetCooldown int64 = 500
)

var (
	// realmPath is this realm's package path, captured in init; the prefix
	// of every registry key returned by TokenKey.
	realmPath string

	// nextTokenID feeds every token a distinct trailing sequence id.
	nextTokenID seqid.ID

	// tokens maps symbol -> *tokenInstance.
	tokens avl.Tree

	// faucetClaims maps caller.String()+"/"+symbol -> last claim height.
	faucetClaims avl.Tree
)

// spec is one mock stock token definition.
type spec struct {
	name   string
	symbol string
}

// specs defines the seven mock stock tokens, in order.
var specs = []spec{
	{"Mock Apple", "mAAPL"},
	{"Mock Microsoft", "mMSFT"},
	{"Mock NVIDIA", "mNVDA"},
	{"Mock Alphabet", "mGOOGL"},
	{"Mock Amazon", "mAMZN"},
	{"Mock Meta", "mMETA"},
	{"Mock Tesla", "mTSLA"},
}

// tokenInstance is a token together with the ledger only this realm holds.
type tokenInstance struct {
	token  *grc20.Token
	ledger *grc20.PrivateLedger
}

func init(cur realm) {
	realmPath = cur.PkgPath()
	for _, s := range specs {
		token, ledger := grc20.NewToken(s.name, s.symbol, TokenDecimals, nextTokenID.Next(), cur)
		tokens.Set(s.symbol, &tokenInstance{token: token, ledger: ledger})
		grc20reg.Register(cross(cur), token, "")
	}
}

// Faucet mints FaucetAmount of the given token to the caller, at most
// once per FaucetCooldown blocks per (caller, symbol). Panics on an
// unknown symbol or an active cooldown.
func Faucet(cur realm, symbol string) {
	inst := mustGetInstance(symbol)
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	key := caller.String() + "/" + symbol
	if v := faucetClaims.Get(key); v != nil {
		last := v.(int64)
		if height-last < FaucetCooldown {
			remaining := FaucetCooldown - (height - last)
			panic(ufmt.Sprintf(
				"mxstocks: faucet cooldown: %s claimed %d blocks ago by %s, wait %d more blocks",
				symbol, height-last, caller.String(), remaining))
		}
	}

	checkErr(inst.ledger.Mint(caller, FaucetAmount))
	faucetClaims.Set(key, height)
	chain.Emit("MxFaucet",
		"symbol", symbol,
		"to", caller.String(),
		"amount", strconv.FormatInt(FaucetAmount, 10),
		"height", strconv.FormatInt(height, 10),
	)
}

// Approve grants spender an allowance of the caller's tokens of the given
// symbol. This is the path a user runs to let the baskets vault pull their
// tokens at deposit time; spender may be any address, including a realm.
// Approve(0) revokes.
func Approve(cur realm, symbol string, spender address, amount int64) {
	inst := mustGetInstance(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).Approve(0, cur, spender, amount))
}

// Transfer moves the caller's tokens of the given symbol to to.
func Transfer(cur realm, symbol string, to address, amount int64) {
	inst := mustGetInstance(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).Transfer(0, cur, to, amount))
}

// TransferFrom moves from's tokens of the given symbol to to, spending
// the caller's allowance (the standard GRC20 pattern).
func TransferFrom(cur realm, symbol string, from, to address, amount int64) {
	inst := mustGetInstance(symbol)
	caller := cur.Previous().Address()
	checkErr(inst.ledger.ImpersonateTeller(caller).TransferFrom(0, cur, from, to, amount))
}

// Symbols returns the seven token symbols in definition order.
func Symbols() []string {
	out := make([]string, len(specs))
	for i, s := range specs {
		out[i] = s.symbol
	}
	return out
}

// BalanceOf returns the raw balance of owner in the given token.
func BalanceOf(symbol string, owner address) int64 {
	return mustGetInstance(symbol).token.BalanceOf(owner)
}

// Allowance returns the remaining allowance spender holds over owner's
// tokens of the given symbol.
func Allowance(symbol string, owner, spender address) int64 {
	return mustGetInstance(symbol).token.Allowance(owner, spender)
}

// TotalSupply returns the total raw supply of the given token.
func TotalSupply(symbol string) int64 {
	return mustGetInstance(symbol).token.TotalSupply()
}

// TokenKey returns the grc20reg registry key of the given symbol, e.g.
// gno.land/r/g1l0l20c08prslvewmhqe6ngmyvdndu37e6akkp6/mxstocks.mAAPL. Baskets reference constituents by
// this key.
func TokenKey(symbol string) string {
	mustGetInstance(symbol)
	return fqname.Construct(realmPath, symbol)
}

// Render serves the realm's web page: the token table with live supply
// and registry keys, ready-made command links per token, and short how
// tos for the faucet and for approving the baskets vault. No state
// changes.
func Render(path string) string {
	if path != "" {
		return "# mxstocks\n\npage not found: " + path + "\n"
	}

	lines := []string{}
	add := func(s string) { lines = append(lines, s) }
	vault := chain.PackageAddress(BasketsPath).String()

	add("# mxstocks")
	add("")
	add("Seven mock stock GRC20 tokens (mAAPL ... mTSLA), each with 6 decimals, minted only through the faucet below. They back the MaxxBaskets demo baskets. Mock tokens for a testnet demo: no value, not audited.")
	add("")

	table := mdtable.Table{Headers: []string{"Symbol", "Name", "Total supply", "Registry key"}}
	for _, s := range specs {
		table.Append([]string{
			s.symbol,
			s.name,
			fmtAmount(TotalSupply(s.symbol)),
			TokenKey(s.symbol),
		})
	}
	add(table.String())
	add("")

	add("## Commands")
	add("")
	add(ufmt.Sprintf("Ready-made links pre-fill a gnoweb transaction form (each needs a connected wallet with gas). Each address can claim %s of each symbol once every %d blocks:", fmtAmount(FaucetAmount), FaucetCooldown))
	add("")
	for _, s := range specs {
		add(ufmt.Sprintf("- **%s**: [faucet](%s), [approve vault %s](%s), [transfer](%s)",
			s.symbol,
			txlink.Realm(realmPath).Call("Faucet", "symbol", s.symbol),
			fmtAmount(FaucetAmount),
			txlink.Realm(realmPath).Call("Approve", "symbol", s.symbol,
				"spender", vault, "amount", strconv.FormatInt(FaucetAmount, 10)),
			txlink.Realm(realmPath).Call("Transfer", "symbol", s.symbol,
				"to", "", "amount", "")))
	}
	add("")

	add("## Get tokens (faucet)")
	add("")
	add(ufmt.Sprintf("Each address can claim %s of each symbol once every %d blocks:", fmtAmount(FaucetAmount), FaucetCooldown))
	add("")
	add("    gnokey maketx call <key-name> --pkgpath " + realmPath +
		" --func Faucet --args mAAPL --chainid <chain-id> --remote <rpc>" +
		" --gas-wanted 2000000 --gas-fee 1000000ugnot --broadcast")
	add("")
	add("## Approve the baskets vault")
	add("")
	add("The vault pulls the exact pro-rata mix from your balance when you deposit. Grant it an allowance first (use 0 to revoke):")
	add("")
	add(ufmt.Sprintf("    gnokey maketx call <key-name> --pkgpath %s --func Approve --args mAAPL %s <amount> --chainid <chain-id> --remote <rpc> --gas-wanted 2000000 --gas-fee 1000000ugnot --broadcast",
		realmPath, vault))
	add("")
	add(ufmt.Sprintf("The baskets vault lives at [%s](%s) (address `%s`) and finds these tokens by their registry keys; every basket page carries its own ready-made faucet and approve links.",
		BasketsPath, strings.TrimPrefix(BasketsPath, runtime.ChainDomain()), vault))
	return strings.Join(lines, "\n")
}

// mustGetInstance resolves a token by symbol, panicking on anything the
// realm did not create.
func mustGetInstance(symbol string) *tokenInstance {
	v := tokens.Get(symbol)
	if v == nil {
		panic("mxstocks: unknown symbol: " + symbol)
	}
	return v.(*tokenInstance)
}

// checkErr turns ledger errors into clear panics at the realm boundary.
func checkErr(err error) {
	if err != nil {
		panic("mxstocks: " + err.Error())
	}
}

// fmtAmount renders a raw 6-decimal amount as a whole.fraction string
// (1000000000 -> "1000.000000"). raw must be non-negative.
func fmtAmount(raw int64) string {
	whole := raw / 1_000_000
	frac := raw % 1_000_000
	s := strconv.FormatInt(frac, 10)
	for len(s) < TokenDecimals {
		s = "0" + s
	}
	return strconv.FormatInt(whole, 10) + "." + s
}
