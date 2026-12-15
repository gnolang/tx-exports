package deposit_escrow

import (
	"chain"
	"strconv"

	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
)

type obligation struct {
	receiver  address
	remaining int64
}

var records = make(map[int64]*obligation)
var liability int64
var locked bool

func Address() address { return chain.PackageAddress(values.DepositEscrowPath) }
func Balance() int64   { return vfusd.BalanceOf(Address()) }
func Liability() int64 { return liability }
func IsSolvent() bool  { return Balance() >= liability }
func Remaining(id int64) int64 {
	if records[id] == nil {
		return 0
	}
	return records[id].remaining
}

func begin(cur realm) {
	if cur.Previous().PkgPath() != values.CorePath || cur.Previous().Address() != chain.PackageAddress(values.CorePath) {
		panic("deposit escrow: core only")
	}
	if locked {
		panic("deposit escrow: locked")
	}
	locked = true
}

func finish() {
	if !IsSolvent() {
		panic("deposit escrow: impaired bucket")
	}
	locked = false
}

// The core measures exact user receipt before recording an obligation. Excess
// physical assets never create a request or enlarge an existing entitlement.
func RecordDeposit(cur realm, id int64, receiver address, amount int64) {
	begin(cur)
	if id <= 0 || amount <= 0 || !receiver.IsValid() || receiver == Address() || receiver == chain.PackageAddress(values.CorePath) || receiver == chain.PackageAddress(values.ClaimEscrowPath) {
		panic("deposit escrow: invalid obligation")
	}
	r := records[id]
	if r == nil {
		r = &obligation{receiver: receiver}
		records[id] = r
	} else if r.receiver != receiver {
		panic("deposit escrow: immutable receiver")
	}
	r.remaining = vmath.Add(r.remaining, amount)
	liability = vmath.Add(liability, amount)
	finish()
}

func release(cur realm, id, amount int64, refund bool) {
	begin(cur)
	if !IsSolvent() {
		panic("deposit escrow: impaired bucket")
	}
	r := records[id]
	if r == nil || amount <= 0 || amount > r.remaining {
		panic("deposit escrow: invalid release")
	}
	receiver := chain.PackageAddress(values.CorePath)
	if refund {
		receiver = r.receiver
	}
	token := vfusd.GetToken()
	before, receiverBefore := Balance(), token.BalanceOf(receiver)
	r.remaining = vmath.Sub(r.remaining, amount)
	liability = vmath.Sub(liability, amount)
	if err := token.RealmTeller(0, cur).Transfer(0, cur, receiver, amount); err != nil {
		panic(err)
	}
	if vmath.Sub(before, Balance()) != amount || vmath.Sub(token.BalanceOf(receiver), receiverBefore) != amount {
		panic("deposit escrow: receipt mismatch")
	}
	finish()
}

func Admit(cur realm, id, amount int64)  { release(cur, id, amount, false) }
func Refund(cur realm, id, amount int64) { release(cur, id, amount, true) }

func GetViewJSON() string {
	return "{\"schemaVersion\":1,\"balance\":\"" + strconv.FormatInt(Balance(), 10) + "\",\"liability\":\"" + strconv.FormatInt(liability, 10) + "\",\"solvent\":" + strconv.FormatBool(IsSolvent()) + "}"
}
