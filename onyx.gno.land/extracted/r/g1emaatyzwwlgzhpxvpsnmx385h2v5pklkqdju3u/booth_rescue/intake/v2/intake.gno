package intake

import (
	"chain/runtime"
	slots "gno.land/r/g1emaatyzwwlgzhpxvpsnmx385h2v5pklkqdju3u/booth_rescue/slotswitch/v1"
)

var claimed = make(map[[3]int]address)
var hasHistory = make(map[[2]int]bool)

// Claim submits one review request for the caller's current confirmed booking
// revision. It records a request, not completion of the appointment.
func Claim(cur realm, clinicID, slotID int) {
	runtime.AssertOriginCall()
	account := cur.Previous().Address()
	if !slots.CanUseBooking(clinicID, slotID, account) {
		panic("current confirmed holder required")
	}
	rev := currentRevision(clinicID, slotID)
	if rev == 0 {
		panic("current confirmed holder required")
	}
	id := [3]int{clinicID, slotID, rev}
	if claimed[id] != "" {
		panic("review already claimed")
	}
	claimed[id] = account
	hasHistory[[2]int{clinicID, slotID}] = true
}

// ClaimedBy reports the claim for the current confirmed booking, not history.
func ClaimedBy(clinicID, slotID int) string {
	if !hasHistory[[2]int{clinicID, slotID}] {
		return ""
	}
	rev := currentRevision(clinicID, slotID)
	return ClaimedByRevision(clinicID, slotID, rev)
}

// ClaimedByRevision retains a record even after a later reassignment or cancellation.
func ClaimedByRevision(clinicID, slotID, revision int) string {
	return claimed[[3]int{clinicID, slotID, revision}].String()
}

// RosterPage returns exactly the requested retained appointment, with typed
// holder/revision fields, without changing or scanning the core package.
func currentRevision(clinicID, slotID int) int {
	if slotID <= 0 {
		return 0
	}
	page := slots.RosterPage(clinicID, slotID-1, 1)
	if len(page) != 1 || page[0].ID != slotID || !page[0].Active ||
		!slots.CanUseBooking(clinicID, slotID, page[0].Holder) {
		return 0
	}
	return page[0].Revision
}

