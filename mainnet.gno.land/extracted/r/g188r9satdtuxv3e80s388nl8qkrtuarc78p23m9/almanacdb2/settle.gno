package almanacdb2

import (
	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// SettleRead is the market settlement path. A market realm sends the fixed
// fee (almanactypes_v1.SettlementFee, 20,000 ugnot) from its own escrow to
// Almanac's native address and calls SettleRead in the same transaction.
//
// SettleRead requires a previous package realm, an existing canonical
// reading and at least one fee in the unallocated ugnot balance. It
// credits the fixed fee to the series and returns the same three scalars
// as the free read GetCanonical.
//
// unsafe.OriginSend() is scoped to the transaction's attached coins and
// is not evidence of that realm transfer: the bank balance is. This
// separation keeps the market's escrow distinct from Credit, which only
// uses actual attached funds.
func SettleRead(cur realm, id string, obs int64) (int64, int64, int64) {
	if !cur.Previous().IsCode() {
		panic("almanac: SettleRead requires a package realm caller")
	}
	value, anchor, recordID, ok := getCanonicalCore(id, obs)
	if !ok {
		panic("almanac: no canonical reading at that key")
	}
	unallocated := bankBalance(realmAddress, almanactypes_v1.DenomUgnot) - totalReserves()
	if unallocated < almanactypes_v1.SettlementFee {
		panic("almanac: insufficient unallocated fee for settlement")
	}
	s, ok := getSeries(id)
	if !ok {
		panic("almanac: unknown series")
	}
	s.Paid += almanactypes_v1.SettlementFee
	saveSeries(s)
	totalPaid += almanactypes_v1.SettlementFee
	return value, anchor, recordID
}
