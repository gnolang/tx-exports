package token

import (
	"chain"
	"strconv"

	"gno.land/p/nt/grc20/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	tok      *grc20.Token
	ledger   *grc20.PrivateLedger
	owner    address
	key      string
)

func init(cur realm) {
	owner = cur.Previous().Address()
	tok, ledger = grc20.NewToken("Imara Spike Dollar", "ISD", 6, 0, cur)
	key = grc20reg.Register(cross(cur), tok, "")
}

func MintOne(cur realm) {
	caller := cur.Previous().Address()
	if caller != owner {
		panic(ErrNotDeployer)
	}
	if err := ledger.Mint(caller, 1_000_000); err != nil {
		panic(ErrMath)
	}
	chain.Emit("spike_mint", "to", string(caller), "amount", "1000000", "registry_key", key)
}

func RegistryKey() string { return key }

func TokenID() string { return tok.ID() }

func BalanceOf(who address) int64 { return tok.BalanceOf(who) }

func Render(path string) string {
	return "# Imara throwaway token spike (ISD)\n\nRegistry: " + key + "\nToken ID: " + tok.ID() + "\nSupply: " + strconv.FormatInt(tok.TotalSupply(), 10)
}
