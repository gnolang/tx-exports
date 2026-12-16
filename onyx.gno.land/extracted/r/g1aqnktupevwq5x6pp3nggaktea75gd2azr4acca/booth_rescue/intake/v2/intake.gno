package intake

import (
	"chain/runtime"
	slots "gno.land/r/g1aqnktupevwq5x6pp3nggaktea75gd2azr4acca/booth_rescue/slotswitch/v2"
)

var claimed = make(map[[2]int]address)

// Claim submits one review request for an exact clinic appointment. This
// independent proof consumer needs no SlotSwitch frontend or backend.
func Claim(cur realm, clinicID, slotID int) {
	runtime.AssertOriginCall()
	account := cur.Previous().Address()
	if !slots.CanUseBooking(clinicID, slotID, account) {
		panic("current confirmed holder required")
	}
	id := [2]int{clinicID, slotID}
	if claimed[id] != "" {
		panic("review already claimed")
	}
	claimed[id] = account
}

func ClaimedBy(clinicID, slotID int) string {
	return claimed[[2]int{clinicID, slotID}].String()
}
