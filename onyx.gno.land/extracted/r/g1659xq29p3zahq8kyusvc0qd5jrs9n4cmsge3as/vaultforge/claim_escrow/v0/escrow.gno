package claim_escrow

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

func Address() address { return chain.PackageAddress(values.ClaimEscrowPath) }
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
		panic("claim escrow: core only")
	}
	if locked {
		panic("claim escrow: locked")
	}
	locked = true
}

func finish() {
	if !IsSolvent() {
		panic("claim escrow: impaired bucket")
	}
	locked = false
}

func RecordClaim(cur realm, id int64, receiver address, amount int64) {
	begin(cur)
	if id <= 0 || amount <= 0 || !receiver.IsValid() || receiver == Address() || receiver == chain.PackageAddress(values.CorePath) || receiver == chain.PackageAddress(values.DepositEscrowPath) {
		panic("claim escrow: invalid obligation")
	}
	r := records[id]
	if r == nil {
		r = &obligation{receiver: receiver}
		records[id] = r
	} else if r.receiver != receiver {
		panic("claim escrow: immutable receiver")
	}
	r.remaining = vmath.Add(r.remaining, amount)
	liability = vmath.Add(liability, amount)
	finish()
}

// Payment accepts no destination. Later funding of a rolled request preserves
// the first recorded receiver even after its earlier claim was paid.
func Pay(cur realm, id int64) int64 {
	begin(cur)
	r := records[id]
	if r == nil {
		panic("claim escrow: unknown claim")
	}
	if r.remaining == 0 {
		locked = false
		return 0
	}
	if !IsSolvent() {
		panic("claim escrow: impaired bucket")
	}
	amount := r.remaining
	token := vfusd.GetToken()
	before, receiverBefore := Balance(), token.BalanceOf(r.receiver)
	r.remaining = 0
	liability = vmath.Sub(liability, amount)
	if err := token.RealmTeller(0, cur).Transfer(0, cur, r.receiver, amount); err != nil {
		panic(err)
	}
	if vmath.Sub(before, Balance()) != amount || vmath.Sub(token.BalanceOf(r.receiver), receiverBefore) != amount {
		panic("claim escrow: receipt mismatch")
	}
	finish()
	return amount
}

func GetViewJSON() string {
	return "{\"schemaVersion\":1,\"balance\":\"" + strconv.FormatInt(Balance(), 10) + "\",\"liability\":\"" + strconv.FormatInt(liability, 10) + "\",\"solvent\":" + strconv.FormatBool(IsSolvent()) + "}"
}
