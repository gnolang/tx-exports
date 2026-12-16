package msm

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/p/nt/grc20/v0"
	"gno.land/r/akkadia/beta/admin"
	"gno.land/r/akkadia/beta/v1/shop"
)

const FrozenChangedEvent = "FrozenChanged"

var (
	// Even a Token can create mutable tellers; keep all capabilities private.
	token  *grc20.Token
	ledger *grc20.PrivateLedger
	frozen bool
)

func init(cur realm) {
	token, ledger = grc20.NewToken("Moonsilver Mark", "msm", 6, 0, cur)
}

// RegisterWithShop publishes the guarded entry points; the shop admin controls acceptance.
func RegisterWithShop(cur realm) {
	accesscontrol.MustGetAdminCaller(0, cur, admin.IsAdmin)
	assertNoCoins(0, cur)
	shop.RegisterToken(cross(cur), GetSymbol(), GetDecimals(), TransferFrom, Transfer, BalanceOf, Allowance)
}

// Mint remains available while frozen. Each successful call issues new tokens.
func Mint(cur realm, to address, amount int64) {
	accesscontrol.MustGetAdminOrOperatorCaller(0, cur, admin.IsAdmin, admin.IsOperator)
	assertNoCoins(0, cur)
	if !to.IsValid() {
		panic("invalid msm recipient")
	}
	if amount <= 0 {
		panic("msm amount must be positive")
	}
	if err := ledger.Mint(to, amount); err != nil {
		panic("msm mint failed: " + err.Error())
	}
}

// SetFrozen preserves existing allowances, which become usable after unfreezing.
func SetFrozen(cur realm, value bool) {
	caller := accesscontrol.MustGetAdminCaller(0, cur, admin.IsAdmin)
	assertNoCoins(0, cur)
	if frozen == value {
		return
	}
	previous := frozen
	frozen = value
	chain.Emit(FrozenChangedEvent,
		"executor", caller.String(),
		"previous", strconv.FormatBool(previous),
		"frozen", strconv.FormatBool(frozen),
	)
}

func Transfer(cur realm, to address, amount int64) {
	assertCanTransfer(0, cur)
	if err := ledger.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic("msm transfer failed: " + err.Error())
	}
}

// Approve also rejects allowance revocation while frozen.
func Approve(cur realm, spender address, amount int64) {
	assertCanTransfer(0, cur)
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic("msm approval failed: " + err.Error())
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	assertCanTransfer(0, cur)
	// Reject self-transfers before touching the allowance.
	if from == to {
		panic("msm transfer failed: cannot send transfer to self")
	}
	if err := ledger.CallerTeller().TransferFrom(0, cur, from, to, amount); err != nil {
		panic("msm transfer failed: " + err.Error())
	}
}

func IsFrozen() bool                         { return frozen }
func GetName() string                        { return token.GetName() }
func GetSymbol() string                      { return token.GetSymbol() }
func GetDecimals() int                       { return token.GetDecimals() }
func TotalSupply() int64                     { return token.TotalSupply() }
func BalanceOf(owner address) int64          { return token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return token.Allowance(owner, spender) }

func assertCanTransfer(_ int, rlm realm) {
	accesscontrol.AssertCurrentRealm(0, rlm)
	assertNoCoins(0, rlm)
	if frozen {
		panic("msm is frozen")
	}
}

func assertNoCoins(_ int, rlm realm) {
	// OriginSend belongs to the origin call, not a subsequent realm relay.
	if rlm.Previous().IsUser() && len(unsafe.OriginSend()) != 0 {
		panic("attached coins not allowed")
	}
}
