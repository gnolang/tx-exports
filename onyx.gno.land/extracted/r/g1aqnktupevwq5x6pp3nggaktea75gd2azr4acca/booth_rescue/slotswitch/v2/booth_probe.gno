package slotswitch

import (
	"chain/runtime"
	"time"
)

// Booth rescue confines the resolver to two exact fallback paths collected
// before either desk declares a disruption. This is not a general allocator.
type boothRescue struct {
	standby           address
	standbyGeneration int
	slots             [4]int
	old               [4]slot
	deskPermit        [4]bool
	// Entries 1,2,3 bind the source holder to an exact destination.
	holderPermit [4]bool
	expiry       int64
	chosen       int
	height       int64
	resolvedAt   int64
}

var boothByClinic = make(map[int]*boothRescue)

func OpenBoothRescue(cur realm, clinicID int, standby address, first, occupied, earlyVacancy, lateVacancy int, expiry int64) {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	if signer(cur) != c.issuers[0] || boothByClinic[clinicID] != nil {
		panic("first desk may configure one booth rescue")
	}
	now := time.Now().Unix()
	if expiry <= now || expiry > c.cutoff || expiry > now+maxClinicSeconds {
		panic("invalid booth rescue expiry")
	}
	r := &boothRescue{
		standby: standby, standbyGeneration: c.bookingGeneration[standby],
		slots: [4]int{first, occupied, earlyVacancy, lateVacancy}, expiry: expiry,
	}
	sees := [2]bool{}
	for i, id := range r.slots {
		if id <= 0 {
			panic("invalid appointment")
		}
		for j := 0; j < i; j++ {
			if r.slots[j] == id {
				panic("appointments must be distinct")
			}
		}
		s := c.slots[id]
		if !s.active || s.start <= expiry || (i < 2) != (s.holder != "") {
			panic("need two current future bookings and two future vacancies")
		}
		r.old[i] = s
		if i < 2 {
			for j, desk := range c.issuers {
				if s.issuer == desk {
					sees[j] = true
				}
				if s.holder == desk {
					panic("desk cannot supply a team permit")
				}
			}
		}
	}
	if r.old[2].start >= r.old[3].start || !sees[0] || !sees[1] ||
		standby == c.issuers[0] || standby == c.issuers[1] ||
		!WaitlistSlotAllowed(clinicID, first, r.old[0].revision, standby) {
		panic("ordered alternatives, separate desks and exact standby choice required")
	}
	boothByClinic[clinicID] = r
}

func boothOpen(clinicID int) *boothRescue {
	r := boothByClinic[clinicID]
	if r == nil || r.height > 0 || time.Now().Unix() >= r.expiry {
		panic("booth rescue unavailable")
	}
	return r
}

// Desk permission is its signed promise to allow the exact displayed slot
// and revision to be used in this recovery. Neither desk signs for the other.
func SetBoothDeskPermit(cur realm, clinicID, slotID, reviewedRevision int, allowed bool) {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	account := signer(cur)
	r := boothOpen(clinicID)
	for index, id := range r.slots {
		if id != slotID {
			continue
		}
		old := r.old[index]
		if account != old.issuer || old.revision != reviewedRevision || c.slots[id] != old {
			panic("original issuing desk and exact appointment revision required")
		}
		r.deskPermit[index] = allowed
		return
	}
	panic("appointment outside approved booth rescue")
}

// Each move permits an exact source and target with their reviewed revisions.
func SetBoothMovePermit(cur realm, clinicID, fromID, fromRev, toID, toRev int, allowed bool) {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	account := signer(cur)
	r := boothOpen(clinicID)
	for dest := 1; dest < 4; dest++ {
		source := 1
		if dest == 1 {
			source = 0
		}
		if r.slots[source] != fromID || r.slots[dest] != toID {
			continue
		}
		if r.old[source].holder != account || r.old[source].revision != fromRev ||
			r.old[dest].revision != toRev || c.slots[fromID] != r.old[source] || c.slots[toID] != r.old[dest] {
			panic("original holder and exact appointment revisions required")
		}
		r.holderPermit[dest] = allowed
		return
	}
	panic("move outside approved booth rescue")
}

func boothPathState(c *clinic, r *boothRescue, dest int, now int64) string {
	if r == nil || r.height > 0 || now >= r.expiry {
		return "closed"
	}
	if c.bookingGeneration[r.standby] != r.standbyGeneration ||
		!WaitlistSlotAllowed(c.id, r.slots[0], r.old[0].revision, r.standby) {
		return "standby choice changed"
	}
	for _, i := range [3]int{0, 1, dest} {
		if c.slots[r.slots[i]] != r.old[i] || now >= r.old[i].start {
			return "appointment changed"
		}
		if !r.deskPermit[i] {
			return "issuing desk permission missing"
		}
	}
	if !r.holderPermit[1] || !r.holderPermit[dest] {
		return "holder permission missing"
	}
	if scheduleConflict(holderSchedule, r.standby, r.old[0].start, bookingRef{}) ||
		scheduleConflict(holderSchedule, r.old[0].holder, r.old[1].start, holderBookingRef(c.id, r.slots[0], r.old[0])) ||
		scheduleConflict(holderSchedule, r.old[1].holder, r.old[dest].start, holderBookingRef(c.id, r.slots[1], r.old[1])) {
		return "conflicts with a confirmed appointment"
	}
	return "available"
}

// A read explains alternatives without changing any appointment.
func BoothPathState(clinicID, vacancyID int) string {
	c := requireAcceptedClinic(clinicID)
	r := boothByClinic[clinicID]
	if r == nil {
		return "closed"
	}
	if vacancyID == r.slots[2] {
		return boothPathState(c, r, 2, time.Now().Unix())
	}
	if vacancyID == r.slots[3] {
		return boothPathState(c, r, 3, time.Now().Unix())
	}
	return "not a fallback appointment"
}

func BoothDecision(clinicID int) int {
	c := requireAcceptedClinic(clinicID)
	r := boothByClinic[clinicID]
	now := time.Now().Unix()
	for dest := 2; dest < 4; dest++ {
		if boothPathState(c, r, dest, now) == "available" {
			return r.slots[dest]
		}
	}
	return 0
}

// Either issuing desk may act once, choosing no times itself. The realm
// re-evaluates both exact paths, prefers the earlier one, or retains everyone.
func RunBoothRescue(cur realm, clinicID int) int {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	account := signer(cur)
	if account != c.issuers[0] && account != c.issuers[1] {
		panic("issuing desk required")
	}
	r := boothOpen(clinicID)
	now := time.Now().Unix()
	dest := 0
	for i := 2; i < 4; i++ {
		if boothPathState(c, r, i, now) == "available" {
			dest = i
			break
		}
	}
	if dest == 0 {
		return 0
	}
	for _, i := range [3]int{0, 1, dest} {
		removeHolderBooking(c, r.slots[i], r.old[i])
	}
	for _, i := range [3]int{0, 1, dest} {
		s := boothNewHolder(r, i)
		c.slots[r.slots[i]] = s
		addHolderBooking(c, r.slots[i], s)
		addConfirmedHolderBooking(c, r.slots[i], s)
	}
	r.chosen = dest
	r.height = runtime.ChainHeight()
	r.resolvedAt = now
	return r.slots[dest]
}

func boothNewHolder(r *boothRescue, index int) slot {
	s := r.old[index]
	if index == 0 {
		s.holder = r.standby
	} else if index == 1 {
		s.holder = r.old[0].holder
	} else {
		s.holder = r.old[1].holder
	}
	s.revision++
	return s
}

func BoothReceipt(clinicID int) ReceiptView {
	c := requireAcceptedClinic(clinicID)
	r := boothByClinic[clinicID]
	if r == nil || r.height <= 0 {
		panic("no settled booth rescue")
	}
	v := ReceiptView{ClinicID: clinicID, ProposalID: r.slots[r.chosen], Height: r.height, Time: r.resolvedAt}
	for _, i := range [3]int{0, 1, r.chosen} {
		id := r.slots[i]
		v.Before = append(v.Before, view(c, id, r.old[i]))
		v.After = append(v.After, view(c, id, boothNewHolder(r, i)))
	}
	return v
}
