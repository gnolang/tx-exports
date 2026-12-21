package shop

import (
	"strconv"
	"strings"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/akkadia/beta/abt"
	"gno.land/r/akkadia/beta/msm"
)

// A token publishes its own entry points under its caller realm path. Only the
// admin can enable that path for purchases or associate its symbol with prices.
type shopToken struct {
	symbol       string
	decimals     int
	transferFrom func(cur realm, from, to address, amount int64)
	transfer     func(cur realm, to address, amount int64)
	balanceOf    func(owner address) int64
	allowance    func(owner, spender address) int64
}

var published = avl.NewTree()
var listed = avl.NewTree()

// Keep each approved symbol bound to its original realm for withdrawals and
// outstanding signed purchases, including after removal and re-listing.
var tokenPaths = make(map[string]string)

// MSM.RegisterWithShop targets v1. Bind both existing ledgers directly.
func init() {
	const path = "gno.land/r/akkadia/beta/abt"
	token := shopToken{"abt", abt.GetDecimals(), abt.TransferFrom, abt.Transfer, abt.BalanceOf, abt.Allowance}
	published.Set(path, token)
	tokenPaths[token.symbol] = path
	listed.Set(token.symbol, true)

	const msmPath = "gno.land/r/akkadia/beta/msm"
	token = shopToken{"msm", msm.GetDecimals(), msm.TransferFrom, msm.Transfer, msm.BalanceOf, msm.Allowance}
	published.Set(msmPath, token)
	tokenPaths[token.symbol] = msmPath
	listed.Set(token.symbol, true)
}

func RegisterToken(cur realm, symbol string, decimals int, transferFrom func(realm, address, address, int64), transfer func(realm, address, int64), balanceOf func(address) int64, allowance func(address, address) int64) {
	accesscontrol.AssertCurrentRealm(0, cur)
	caller := cur.Previous()
	if !caller.IsCode() {
		panic("token realm required")
	}
	key := strings.ToLower(symbol)
	if len(key) == 0 || len(key) > 32 || key == "gno" || key == "gnot" || key == "ugnot" || decimals < 0 || decimals > 18 {
		panic("invalid token metadata")
	}
	for i := 0; i < len(key); i++ {
		if !(key[i] >= 'a' && key[i] <= 'z' || i > 0 && key[i] >= '0' && key[i] <= '9') {
			panic("invalid token symbol")
		}
	}
	if transferFrom == nil || transfer == nil || balanceOf == nil || allowance == nil {
		panic("missing token function")
	}
	path := caller.PkgPath()
	if published.Has(path) {
		return
	}
	published.Set(path, shopToken{key, decimals, transferFrom, transfer, balanceOf, allowance})
}

func AddToken(cur realm, path string) {
	assertAdmin(0, cur)
	value := published.Get(path)
	if value == nil {
		panic("unregistered token realm")
	}
	key := value.(shopToken).symbol
	if previous, ok := tokenPaths[key]; ok && previous != path {
		panic("token symbol already configured")
	}
	tokenPaths[key] = path
	listed.Set(key, true)
}

func RemoveToken(cur realm, path string) {
	assertAdmin(0, cur)
	value := published.Get(path)
	if value == nil {
		panic("unregistered token realm")
	}
	key := value.(shopToken).symbol
	if tokenPaths[key] != path || !listed.Has(key) {
		panic("unsupported shop token")
	}
	listed.Remove(key)
}

func ListTokens() []map[string]string {
	rows := []map[string]string{}
	listed.Iterate("", "", func(key string, _ any) bool {
		path := tokenPaths[key]
		token := published.Get(path).(shopToken)
		rows = append(rows, map[string]string{
			"symbol": strings.ToUpper(key), "path": path, "decimals": strconv.Itoa(token.decimals),
		})
		return false
	})
	return rows
}

func knownToken(key string) shopToken {
	path, ok := tokenPaths[key]
	if !ok {
		panic("unsupported shop token")
	}
	return published.Get(path).(shopToken)
}

func TokenBalance(key string, owner address) int64 { return knownToken(key).balanceOf(owner) }
func TokenAllowance(key string, owner, spender address) int64 {
	return knownToken(key).allowance(owner, spender)
}
