package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/r/nt/grc20reg/v0"
)

// Funds arrive by plain transfers to Address():
// a bank send of ugnot, a GRC20 Transfer, or (for a recorded donation) Deposit with ugnot attached.
// Only RoleTreasuryManager members can move them out.

// Deposit records the ugnot attached to the call as a donation.
// It must be a direct MsgCall:
// coins attached to an outer call reach the treasury only when they are sent to it.
func Deposit(cur realm, memo string) {
	if !cur.Previous().IsUserCall() {
		fail(ErrInvalidArgument, "attach "+Denom+" to a direct MsgCall")
	}

	checkMemo(memo)

	caller := cur.Previous().Address()
	amount := attachedAmount(unsafe.OriginSend())
	emitDeposited(caller, amount, memo)
}

// Withdraw sends amount ugnot from the treasury to `to`.
// RoleTreasuryManager only.
func Withdraw(cur realm, to address, amount int64, memo string) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	assertManager(caller)
	checkWithdrawal(to, amount, memo)

	if balance := Balance(); amount > balance {
		fail(ErrInsufficient, "treasury holds "+strconv.FormatInt(balance, 10)+" "+Denom)
	}

	emitWithdrawn(Denom, to, amount, caller, memo)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

// WithdrawToken sends amount of a grc20reg token to `to`.
// tokenKey is the registry key, such as "gno.land/r/demo/defi/foo20.FOO".
// RoleTreasuryManager only.
func WithdrawToken(cur realm, tokenKey string, to address, amount int64, memo string) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	assertManager(caller)
	checkWithdrawal(to, amount, memo)

	token := grc20reg.Get(tokenKey)
	if token == nil {
		fail(ErrNotFound, "unknown GRC20 token "+strconv.Quote(tokenKey))
	}

	if balance := token.BalanceOf(Address()); amount > balance {
		fail(ErrInsufficient, "treasury holds "+strconv.FormatInt(balance, 10)+" "+tokenKey)
	}

	emitWithdrawn(tokenKey, to, amount, caller, memo)
	grc20reg.Transfer(0, cur, tokenKey, to, amount)
}
