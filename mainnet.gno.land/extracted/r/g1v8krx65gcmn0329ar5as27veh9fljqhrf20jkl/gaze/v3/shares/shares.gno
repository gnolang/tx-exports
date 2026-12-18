// Package shares is the ERC-6909 style multi token contract of Gaze.
//
// PAMM.sol, PM.sol, and ZAMM all keep their share balances inside the ERC6909
// implementation that PAMM inherits. Gno realms cannot share internal storage,
// so that token contract becomes its own realm. Markets mint and burn through
// this realm, the AMM holds pool inventory here, and users transfer positions
// between themselves here.
//
// Derived from z-fi/pm (https://github.com/z-fi/pm), Copyright (c) 2026 zOrg,
// used under the MIT License; the notice is in NOTICE.md in this package.
// The economic design is theirs; the Gno adaptation is described in
// docs/PORTING.md. See README.md for the credit.
package shares

import (
	"chain"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"
	"strings"

	"chain/runtime/unsafe"

	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/ledger"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/onbloc/uint256/v0"
)

// Realm paths that may mint, burn and move shares. Every path in this list is
// part of the deployment, and no user supplied value can extend it. The first
// of these realms that mints an id becomes its issuer: afterwards only the
// issuer mints or burns the id, and only the issuer or a custodian moves it.
const (
	PammPath      = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
	AmmPath       = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	PmPath        = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pm"
	RouterPath    = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/router"
	GaspPath      = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/gaspm"
	OrderbookPath = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/orderbook"
	PmRouterPath  = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pmrouter"
	ResolverPath  = "gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/resolver"
)

var (
	led     *ledger.Ledger
	issuers *avl.Tree // id -> package path of the realm that first minted it
)

func init() {
	led = ledger.NewLedger()
	issuers = avl.NewTree()
}

func isMinter(path string) bool {
	switch path {
	case PammPath, AmmPath, PmPath, RouterPath, GaspPath, OrderbookPath, PmRouterPath, ResolverPath:
		return true
	}
	return false
}

// isCustodian reports whether a minter realm holds shares that another realm
// issued: the AMM holds pool inventory, the router holds vault positions, and
// the orderbook and pmrouter hold escrowed orders. A custodian may move any id.
func isCustodian(path string) bool {
	switch path {
	case AmmPath, RouterPath, OrderbookPath, PmRouterPath:
		return true
	}
	return false
}

// requireMinter returns the package path of the calling realm, which must be a
// minter realm.
func requireMinter() string {
	prev := unsafe.PreviousRealm().PkgPath()
	if !isMinter(prev) {
		errors.Fail(errors.Unauthorized, "caller may not mint or burn shares")
	}
	return prev
}

// requireIssuer refuses a change of id by a realm other than its issuer. An id
// that no realm has minted has no supply, and no issuer yet.
func requireIssuer(id, path string) {
	if issuer := IssuerOf(id); issuer != "" && issuer != path {
		errors.Fail(errors.Unauthorized, "share id was issued by another realm")
	}
}

// IssuerOf returns the package path of the realm that first minted id, or an
// empty string when no realm has minted it.
func IssuerOf(id string) string {
	v := issuers.Get(id)
	if v == nil {
		return ""
	}
	return v.(string)
}

// BalanceOf returns the balance of owner for id.
func BalanceOf(owner address, id string) *uint256.Uint {
	return led.BalanceOf(owner, id)
}

// TotalSupply returns the outstanding supply of id.
func TotalSupply(id string) *uint256.Uint {
	return led.TotalSupply(id)
}

// IsOperator reports whether operator may move owner shares.
func IsOperator(owner, operator address) bool {
	return led.IsOperator(owner, operator)
}

// Allowance returns the approved amount of spender for owner and id.
func Allowance(owner, spender address, id string) *uint256.Uint {
	return led.Allowance(owner, spender, id)
}

// Transfer moves shares from the caller to receiver.
func Transfer(cur realm, receiver address, id string, amount int64) {
	units := math.Amount("amount", amount)
	errors.RequireAddress("receiver", receiver)
	caller := unsafe.PreviousRealm().Address()
	if caller == receiver {
		return
	}
	led.Transfer(caller, receiver, id, units)
	emitShare("ShareTransfer", caller, receiver, id, units)
}

// TransferFrom moves shares on behalf of sender after an operator or allowance
// check.
func TransferFrom(cur realm, sender, receiver address, id string, amount int64) {
	errors.RequireAddress("sender", sender)
	errors.RequireAddress("receiver", receiver)
	caller := unsafe.PreviousRealm().Address()
	units := math.Amount("amount", amount)
	led.TransferFrom(caller, sender, receiver, id, units)
	if sender != receiver {
		emitShare("ShareTransfer", sender, receiver, id, units)
	}
}

// Approve takes a decimal allowance so a wallet can set the full uint256
// range, including the ledger's unlimited allowance of 2^256 - 1.
func Approve(cur realm, spender address, id string, amount string) {
	errors.RequireAddress("spender", spender)
	owner := unsafe.PreviousRealm().Address()
	led.Approve(owner, spender, id, math.ParseDecimal(amount))
}

// SetOperator authorizes or revokes an operator.
func SetOperator(cur realm, operator address, approved bool) {
	errors.RequireAddress("operator", operator)
	owner := unsafe.PreviousRealm().Address()
	led.SetOperator(owner, operator, approved)
}

// Mint creates shares. Only a minter realm may call it, and the first one that
// mints an id becomes its issuer. Each market realm derives its ids under its
// own package path, so no two realms should ever mint one id; the issuer record
// enforces that here as well, because a realm that minted the ids of another
// realm's market could sell shares that the other realm then pays out.
func Mint(cur realm, to address, id string, amount *uint256.Uint) {
	path := requireMinter()
	requireIssuer(id, path)
	if !issuers.Has(id) {
		issuers.Set(id, path)
	}
	led.Mint(to, id, amount)
	emitShare("ShareMint", address(""), to, id, amount)
}

// Burn destroys shares. Only the issuer of the id may call it.
func Burn(cur realm, from address, id string, amount *uint256.Uint) {
	requireIssuer(id, requireMinter())
	led.Burn(from, id, amount)
	emitShare("ShareBurn", from, address(""), id, amount)
}

// Move is the internal transfer used between realms that hold custody. It skips
// the allowance check because both endpoints are realm accounts of the
// deployment. The issuer of the id and the custodian realms may call it.
func Move(cur realm, from, to address, id string, amount *uint256.Uint) {
	path := requireMinter()
	if !isCustodian(path) {
		requireIssuer(id, path)
	}
	if from == to {
		return
	}
	led.Transfer(from, to, id, amount)
	emitShare("ShareTransfer", from, to, id, amount)
}

// Share events expose every successful supply or custody change without
// retaining transaction history in realm state. Consumers must trust the
// emitting shares realm and use operatorPath to distinguish user transfers
// from transfers into protocol custody. A zero amount changes no ownership.
func emitShare(name string, from, to address, id string, amount *uint256.Uint) {
	if amount.IsZero() {
		return
	}
	previous := unsafe.PreviousRealm()
	attributes := []string{"version", "1", "tokenId", id, "amount", amount.String(),
		"operator", previous.Address().String(), "operatorPath", previous.PkgPath()}
	if name != "ShareMint" {
		attributes = append(attributes, "from", from.String())
	}
	if name != "ShareBurn" {
		attributes = append(attributes, "to", to.String())
	}
	chain.Emit(name, attributes...)
}

// SupplyCount returns the number of token ids with supply.
func SupplyCount() int {
	return led.SupplyCount()
}

// Render shows the ledger summary or a single balance.
func Render(path string) string {
	if path == "" {
		var b strings.Builder
		b.WriteString("# Gaze share ledger\n\n")
		b.WriteString("ids with supply: " + itoa(led.SupplyCount()) + "\n")
		ids := led.Ids(25)
		for _, id := range ids {
			b.WriteString("- " + id + ": " + led.TotalSupply(id).String() + "\n")
		}
		return b.String()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "total" {
		return led.TotalSupply(parts[1]).String() + "\n"
	}
	return "unknown path\n"
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	digits := ""
	neg := v < 0
	if neg {
		v = -v
	}
	for v > 0 {
		digits = string(rune('0'+v%10)) + digits
		v /= 10
	}
	if neg {
		return "-" + digits
	}
	return digits
}
