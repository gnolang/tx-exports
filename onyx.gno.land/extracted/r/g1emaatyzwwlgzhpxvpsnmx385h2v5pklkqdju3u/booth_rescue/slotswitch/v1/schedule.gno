package slotswitch

type bookingRef struct {
	clinicID int
	slotID   int
	start    int64
	revision int
}

type schedule map[address]map[int64]bookingRef

var holderSchedule = make(schedule)
var issuerSchedule = make(schedule)

// All appointments have equal duration. A non-overlapping calendar can
// contain at most one appointment beginning in each duration-sized bucket.
func scheduleConflict(index schedule, account address, start int64, released bookingRef) bool {
	calendar := index[account]
	bucket := start / appointmentSeconds
	for candidate := bucket - 1; candidate <= bucket+1; candidate++ {
		existing := calendar[candidate]
		if existing.slotID != 0 && existing != released &&
			start > existing.start-appointmentSeconds && existing.start > start-appointmentSeconds {
			return true
		}
	}
	return false
}

func addSchedule(index schedule, account address, ref bookingRef) {
	calendar := index[account]
	if calendar == nil {
		calendar = make(map[int64]bookingRef)
		index[account] = calendar
	}
	calendar[ref.start/appointmentSeconds] = ref
}

func removeSchedule(index schedule, account address, ref bookingRef) {
	calendar := index[account]
	bucket := ref.start / appointmentSeconds
	if calendar[bucket] != ref {
		return
	}
	delete(calendar, bucket)
	if len(calendar) == 0 {
		delete(index, account)
	}
}

func holderBookingRef(clinicID, slotID int, s slot) bookingRef {
	return bookingRef{clinicID: clinicID, slotID: slotID, start: s.start, revision: s.revision}
}

func issuerBookingRef(clinicID, slotID int, start int64) bookingRef {
	return bookingRef{clinicID: clinicID, slotID: slotID, start: start}
}

func addHolderBooking(c *clinic, slotID int, s slot) {
	if s.holder == "" {
		return
	}
	c.activeByHolder[s.holder] = slotID
	c.bookingGeneration[s.holder]++
}

func addConfirmedHolderBooking(c *clinic, slotID int, s slot) {
	if s.holder != "" {
		addSchedule(holderSchedule, s.holder, holderBookingRef(c.id, slotID, s))
	}
}

func removeHolderBooking(c *clinic, slotID int, s slot) {
	if s.holder == "" {
		return
	}
	removeSchedule(holderSchedule, s.holder, holderBookingRef(c.id, slotID, s))
	delete(c.activeByHolder, s.holder)
	c.bookingGeneration[s.holder]++
}

func planTimeConflict(c *clinic, p *plan) bool {
	for i := 0; i < p.size; i++ {
		destination := (i + 1) % p.size
		old := p.old[i]
		released := holderBookingRef(c.id, p.slots[i], old)
		if scheduleConflict(holderSchedule, old.holder, p.old[destination].start, released) {
			return true
		}
	}
	return false
}
