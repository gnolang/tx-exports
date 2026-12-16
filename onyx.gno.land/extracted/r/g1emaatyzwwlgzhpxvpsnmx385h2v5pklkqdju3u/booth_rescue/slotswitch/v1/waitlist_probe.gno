package slotswitch

// Private feasibility probe. This deliberately supports one fixed path of
// three appointments in a clinic, not a general waitlist or matching policy.
import (
	"chain/runtime"
	"time"
)

type waitlistSlotChoice struct {
	slotID   int
	revision int
	version  int
}

var waitlistSlotChoices = make(map[int]map[address]waitlistSlotChoice)

// DeclareWaitlistSlot is one signed possible slot, not a general availability clock.
func DeclareWaitlistSlot(cur realm, clinicID, slotID, expectedRevision int) {
	runtime.AssertOriginCall()
	account := signer(cur)
	c := requireAcceptedClinic(clinicID)
	slot := c.slots[slotID]
	now := time.Now().Unix()
	if c.members[account] == "" || c.activeByHolder[account] != 0 {
		panic("standby must be enrolled and unbooked")
	}
	if !slot.active || slot.revision != expectedRevision || now >= slot.start || now >= c.cutoff {
		panic("standby slot unavailable or changed")
	}
	choices := waitlistSlotChoices[clinicID]
	if choices == nil {
		choices = make(map[address]waitlistSlotChoice)
		waitlistSlotChoices[clinicID] = choices
	}
	choices[account] = waitlistSlotChoice{
		slotID: slotID, revision: expectedRevision, version: choices[account].version + 1,
	}
}

// WaitlistSlotAllowed is the eligibility rule of this waitlist only. It does
// not grant a booking or modify the normal V5 issuer assignment workflow.
func WaitlistSlotAllowed(clinicID, slotID, expectedRevision int, standby address) bool {
	c := clinics[clinicID]
	if c == nil || !c.accepted || c.members[standby] == "" || c.activeByHolder[standby] != 0 {
		return false
	}
	choice := waitlistSlotChoices[clinicID][standby]
	slot := c.slots[slotID]
	now := time.Now().Unix()
	return choice.version != 0 && choice.slotID == slotID && choice.revision == expectedRevision &&
		slot.active && slot.revision == expectedRevision && now < slot.start && now < c.cutoff
}

type waitlistPlan struct {
	choiceVersion     int
	slots             [3]int
	old               [3]slot
	standby           address
	standbyGeneration int
	expiry            int64
	approved          [5]bool
	void              bool
	height            int64
	settledAt         int64
}

const maxWaitlistProposals = 4

var waitlistByClinic = make(map[int][]*waitlistPlan)

func ProposeWaitlist(cur realm, clinicID int, standby address, first, second, last, revFirst, revSecond, revLast int, expiry int64) int {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	if signer(cur) != c.issuers[0] {
		panic("first desk must open waitlist plan")
	}
	if standby == "" || c.members[standby] == "" || c.activeByHolder[standby] != 0 {
		panic("standby must be enrolled and unbooked")
	}
	if !WaitlistSlotAllowed(clinicID, first, revFirst, standby) {
		panic("standby did not allow this first slot")
	}
	plans := waitlistByClinic[clinicID]
	if len(plans) >= maxWaitlistProposals {
		panic("local waitlist proposal cap")
	}
	if len(plans) > 0 && waitlistState(c, plans[len(plans)-1], time.Now().Unix()) == "open" {
		panic("previous waitlist plan remains open")
	}
	ids := [3]int{first, second, last}
	revisions := [3]int{revFirst, revSecond, revLast}
	if first == second || first == last || second == last {
		panic("waitlist slots must be distinct")
	}
	now := time.Now().Unix()
	if expiry <= now || expiry > c.cutoff || expiry > now+maxClinicSeconds {
		panic("invalid waitlist expiry")
	}
	p := &waitlistPlan{slots: ids, standby: standby, standbyGeneration: c.bookingGeneration[standby], expiry: expiry}
	p.choiceVersion = waitlistSlotChoices[clinicID][standby].version
	seen := [2]bool{}
	for i, id := range ids {
		s := c.slots[id]
		if !s.active || s.revision != revisions[i] || expiry >= s.start {
			panic("waitlist slot unavailable or changed")
		}
		if (i < 2 && s.holder == "") || (i == 2 && s.holder != "") {
			panic("need two booked slots followed by a vacancy")
		}
		p.old[i] = s
		for j, desk := range c.issuers {
			if desk == s.issuer {
				seen[j] = true
			}
		}
	}
	if !seen[0] || !seen[1] {
		panic("waitlist proof requires two issuing desks")
	}
	if c.issuers[0] == standby || c.issuers[1] == standby ||
		c.issuers[0] == p.old[0].holder || c.issuers[1] == p.old[0].holder ||
		c.issuers[0] == p.old[1].holder || c.issuers[1] == p.old[1].holder {
		panic("waitlist proof requires independent team and desk accounts")
	}
	if waitlistConflict(c, p) {
		panic("waitlist move conflicts with a confirmed booking")
	}
	waitlistByClinic[clinicID] = append(plans, p)
	return len(plans) + 1
}

func waitlistSigners(c *clinic, p *waitlistPlan) [5]address {
	return [5]address{c.issuers[0], c.issuers[1], p.standby, p.old[0].holder, p.old[1].holder}
}

func waitlistConflict(c *clinic, p *waitlistPlan) bool {
	if scheduleConflict(holderSchedule, p.standby, p.old[0].start, bookingRef{}) {
		return true
	}
	for i := 0; i < 2; i++ {
		old := p.old[i]
		released := holderBookingRef(c.id, p.slots[i], old)
		if scheduleConflict(holderSchedule, old.holder, p.old[i+1].start, released) {
			return true
		}
	}
	return false
}

func waitlistPlanFor(clinicID, planID int) *waitlistPlan {
	plans := waitlistByClinic[clinicID]
	if planID < 1 || planID > len(plans) {
		panic("unknown waitlist plan")
	}
	return plans[planID-1]
}

func waitlistState(c *clinic, p *waitlistPlan, now int64) string {
	if p.height > 0 {
		return "settled"
	}
	if p.void {
		return "void"
	}
	if now >= p.expiry {
		return "expired"
	}
	if waitlistSlotChoices[c.id][p.standby].version != p.choiceVersion ||
		!WaitlistSlotAllowed(c.id, p.slots[0], p.old[0].revision, p.standby) {
		return "stale"
	}
	if c.activeByHolder[p.standby] != 0 || c.bookingGeneration[p.standby] != p.standbyGeneration {
		return "stale"
	}
	for i, id := range p.slots {
		if c.slots[id] != p.old[i] {
			return "stale"
		}
	}
	if waitlistConflict(c, p) {
		return "blocked"
	}
	return "open"
}

func SetWaitlistApproval(cur realm, clinicID, planID int, approve bool) {
	runtime.AssertOriginCall()
	account := signer(cur)
	c := requireAcceptedClinic(clinicID)
	p := waitlistPlanFor(clinicID, planID)
	state := waitlistState(c, p, time.Now().Unix())
	if state != "open" && (approve || state != "blocked") {
		panic("waitlist plan is " + state)
	}
	for i, required := range waitlistSigners(c, p) {
		if account != required {
			continue
		}
		if !approve {
			// Close the proposal permanently so its remaining approvals cannot
			// ever revive it, even when the slot revisions remain unchanged.
			p.void = true
		}
		p.approved[i] = approve
		return
	}
	panic("waitlist participant required")
}

func SettleWaitlist(cur realm, clinicID, planID int) {
	runtime.AssertOriginCall()
	c := requireAcceptedClinic(clinicID)
	if signer(cur) != c.issuers[0] {
		panic("first desk must settle waitlist plan")
	}
	p := waitlistPlanFor(clinicID, planID)
	now := time.Now().Unix()
	if state := waitlistState(c, p, now); state != "open" {
		panic("waitlist plan is " + state)
	}
	for _, approved := range p.approved {
		if !approved {
			panic("all five waitlist approvals required")
		}
	}
	// Check everything before changing any holder or calendar.
	for i, id := range p.slots {
		removeHolderBooking(c, id, p.old[i])
	}
	for i, id := range p.slots {
		s := p.old[i]
		s.holder = p.standby
		if i > 0 {
			s.holder = p.old[i-1].holder
		}
		s.revision++
		c.slots[id] = s
		addHolderBooking(c, id, s)
		addConfirmedHolderBooking(c, id, s)
	}
	p.height = runtime.ChainHeight()
	p.settledAt = now
}

func WaitlistState(clinicID, planID int) string {
	return waitlistState(requireClinic(clinicID), waitlistPlanFor(clinicID, planID), time.Now().Unix())
}

func WaitlistApprovalCount(clinicID, planID int) int {
	count := 0
	for _, approved := range waitlistPlanFor(clinicID, planID).approved {
		if approved {
			count++
		}
	}
	return count
}

func WaitlistReceipt(clinicID, planID int) ReceiptView {
	c := requireClinic(clinicID)
	p := waitlistPlanFor(clinicID, planID)
	if p.height <= 0 {
		panic("settled waitlist plan required")
	}
	r := ReceiptView{ClinicID: clinicID, ProposalID: planID, Height: p.height, Time: p.settledAt}
	for i, id := range p.slots {
		revised := p.old[i]
		revised.holder = p.standby
		if i > 0 {
			revised.holder = p.old[i-1].holder
		}
		revised.revision++
		r.Before = append(r.Before, view(c, id, p.old[i]))
		r.After = append(r.After, view(c, id, revised))
	}
	return r
}

// CanUseBooking lets a separate consumer enforce current holder authority
// without relying on the frontend or treating a historical receipt as current.
func CanUseBooking(clinicID, slotID int, account address) bool {
	c := clinics[clinicID]
	if account == "" || c == nil || !c.accepted {
		return false
	}
	s := c.slots[slotID]
	return s.active && s.holder == account && BookingConfirmed(clinicID, slotID, s.revision)
}
