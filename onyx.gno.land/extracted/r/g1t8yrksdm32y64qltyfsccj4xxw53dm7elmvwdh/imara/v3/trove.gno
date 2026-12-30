package imara

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

func incoming(cur realm) uint64 {
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic(ErrBadSend)
	}
	return uint64(sent[0].Amount)
}

func noSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic(ErrBadSend)
	}
}

func sendGNOT(cur realm, to address, amount uint64) {
	if amount == 0 {
		return
	}
	if amount > maxAmount {
		panic(ErrMath)
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: int64(amount)}})
}

func troveEvent(name string, who address, t Trove) {
	chain.Emit(name, "owner", string(who), "collateral", u(t.Collateral), "debt", u(t.Debt))
}

func OpenTrove(cur realm, amount uint64) {
	coll := incoming(cur)
	requireNotPaused()
	price := riskPrice()
	positive(amount)
	who := cur.Previous().Address()
	if GetTrove(who).Debt != 0 {
		panic(ErrTroveExists)
	}
	fee := mulDivUp(amount, borrowFeeBps, 10000)
	debt := add(add(amount, fee), LiquidationReserve)
	withinCap(debt)
	next := Trove{coll, debt}
	safeTrove(next, price)
	checkBrake(Trove{}, next, price, true)
	putTrove(who, next)
	mint(cur, who, amount)
	payBorrowFee(cur, fee)
	mint(cur, reserveAddress, LiquidationReserve)
	troveEvent("trove_open", who, next)
	observe(price)
}

func AddColl(cur realm) {
	amount := incoming(cur)
	who := cur.Previous().Address()
	next := ownedTrove(who)
	next.Collateral = add(next.Collateral, amount)
	putTrove(who, next)
	troveEvent("trove_add_coll", who, next)
}

func WithdrawColl(cur realm, amount uint64) {
	noSend(cur)
	requireNotPaused()
	price := riskPrice()
	positive(amount)
	who := cur.Previous().Address()
	old := ownedTrove(who)
	next := old
	if amount > next.Collateral {
		panic(ErrBelowMCR)
	}
	next.Collateral -= amount
	safeTrove(next, price)
	checkBrake(old, next, price, false)
	putTrove(who, next)
	troveEvent("trove_withdraw_coll", who, next)
	observe(price)
	sendGNOT(cur, who, amount)
}

func Borrow(cur realm, amount uint64) {
	noSend(cur)
	requireNotPaused()
	price := riskPrice()
	positive(amount)
	who := cur.Previous().Address()
	old := ownedTrove(who)
	next := old
	fee := mulDivUp(amount, borrowFeeBps, 10000)
	withinCap(add(amount, fee))
	next.Debt = add(next.Debt, add(amount, fee))
	safeTrove(next, price)
	checkBrake(old, next, price, false)
	putTrove(who, next)
	mint(cur, who, amount)
	payBorrowFee(cur, fee)
	troveEvent("trove_borrow", who, next)
	observe(price)
}

func Repay(cur realm, amount uint64) {
	noSend(cur)
	positive(amount)
	who := cur.Previous().Address()
	next := ownedTrove(who)
	if amount > next.Debt-LiquidationReserve || next.Debt-LiquidationReserve-amount < MinNetDebt {
		panic(ErrBelowMinDebt)
	}
	requireIMD(who, amount)
	next.Debt -= amount
	putTrove(who, next)
	burn(cur, who, amount)
	troveEvent("trove_repay", who, next)
}

func CloseTrove(cur realm) {
	noSend(cur)
	who := cur.Previous().Address()
	old := ownedTrove(who)
	requireIMD(who, old.Debt-LiquidationReserve)
	putTrove(who, Trove{})
	burn(cur, who, old.Debt-LiquidationReserve)
	burn(cur, reserveAddress, LiquidationReserve)
	troveEvent("trove_close", who, old)
	sendGNOT(cur, who, old.Collateral)
}
