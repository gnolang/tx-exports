package leash

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

// Deposit credits the GNOT sent with this call to the caller's vault.
func Deposit(cur realm) {
	// OriginSend is only trustworthy for a direct user call (D-005).
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUser)
	}
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic(ErrInvalidAmount)
	}
	if len(sent) != 1 || sent[0].Denom != ugnot {
		panic(ErrBadDenom)
	}
	amount := sent[0].Amount
	mustPositive(amount)
	owner := cur.Previous().Address()
	newBal := creditedBalance(owner, ugnot, amount)

	setBalance(owner, ugnot, newBal)
	emitVault("Deposited", owner, ugnot, amount)
}

// Withdraw pays amount ugnot from the caller's vault back to the caller.
func Withdraw(cur realm, amount int64) {
	mustPositive(amount)
	owner := cur.Previous().Address()
	newBal := debitedBalance(owner, ugnot, amount)

	setBalance(owner, ugnot, newBal)
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), owner, chain.NewCoins(chain.NewCoin(ugnot, amount)))
	emitVault("Withdrawn", owner, ugnot, amount)
}

// DepositToken pulls amount of a listed GRC20 from the caller, who must first Approve this realm.
func DepositToken(cur realm, tokenKey string, amount int64) {
	tok := mustToken(tokenKey)
	mustPositive(amount)
	owner := cur.Previous().Address()
	newBal := creditedBalance(owner, tokenKey, amount)

	// Pull before credit is safe: a failed pull panics and reverts, and listed tokens make no callbacks.
	checkErr(tok.RealmTeller(0, cur).TransferFrom(0, cur, owner, cur.Address(), amount))
	setBalance(owner, tokenKey, newBal)
	emitVault("Deposited", owner, tokenKey, amount)
}

// WithdrawToken pays amount of a listed GRC20 from the caller's vault back to the caller.
func WithdrawToken(cur realm, tokenKey string, amount int64) {
	tok := mustToken(tokenKey)
	mustPositive(amount)
	owner := cur.Previous().Address()
	newBal := debitedBalance(owner, tokenKey, amount)

	setBalance(owner, tokenKey, newBal)
	checkErr(tok.RealmTeller(0, cur).Transfer(0, cur, owner, amount))
	emitVault("Withdrawn", owner, tokenKey, amount)
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}

func emitVault(event string, owner address, tokenKey string, amount int64) {
	chain.Emit(event, "owner", owner.String(), "token", tokenKey, "amount", strconv.FormatInt(amount, 10))
}
