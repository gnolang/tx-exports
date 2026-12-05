package pickproof

import (
	"chain"
	"strconv"
	"time"
)

// Claim confirms the caller's offered slot before the deadline.
func Claim(cur realm, id string) {
	r := mustGet(id)
	if r.State != StateClaiming {
		panic("round is not in its claim period")
	}
	if time.Now().Unix() > r.Deadline {
		panic("claim deadline has passed; call Advance")
	}
	caller := cur.Previous().Address()
	p := position(r, caller)
	if p < 0 || r.SlotState[p] != SlotOffered {
		panic("you have no open offer in this round")
	}
	r.SlotState[p] = SlotClaimed
	r.Claimed++
	chain.Emit("Claimed", "id", id, "winner", caller.String(), "position", strconv.Itoa(p+1))

	if r.Claimed == slotsToFill(r) {
		complete(r, time.Now().Unix())
	}
}

// Advance runs after a claim deadline. Anyone can call it. Unclaimed offers
// expire and the free slots are offered to the next entrants in the recorded
// order. Nobody can skip or reorder the queue.
func Advance(cur realm, id string) {
	r := mustGet(id)
	if r.State != StateClaiming {
		panic("round is not in its claim period")
	}
	now := time.Now().Unix()
	if now <= r.Deadline {
		panic("claim deadline has not passed")
	}
	for p := 0; p < r.offerEnd; p++ {
		if r.SlotState[p] == SlotOffered {
			r.SlotState[p] = SlotExpired
			r.ForfeitPot += r.Deposit
			chain.Emit("Expired", "id", id, "position", strconv.Itoa(p+1))
		}
	}
	free := r.Slots - r.Claimed
	next := r.offerEnd + free
	if next > len(r.Order) {
		next = len(r.Order)
	}
	if free <= 0 || next == r.offerEnd {
		complete(r, now) // waitlist exhausted
		return
	}
	r.Batch++
	for p := r.offerEnd; p < next; p++ {
		r.SlotState[p] = SlotOffered
		r.OfferBatch[p] = r.Batch
		chain.Emit("Promoted", "id", id, "position", strconv.Itoa(p+1))
	}
	r.offerEnd = next
	r.Deadline = now + r.ClaimWindow
}

func startClaims(r *Round, now int64) {
	n := len(r.Order)
	r.SlotState = make([]int, n)
	r.OfferBatch = make([]int, n)
	for i, a := range r.Order {
		r.posOf.Set(a.String(), i)
	}
	end := r.Slots
	if end > n {
		end = n
	}
	r.Batch = 1
	for p := 0; p < end; p++ {
		r.SlotState[p] = SlotOffered
		r.OfferBatch[p] = 1
	}
	r.offerEnd = end
	r.Deadline = now + r.ClaimWindow
}

// slotsToFill is how many claims complete the round early.
func slotsToFill(r *Round) int {
	if r.Slots < len(r.Order) {
		return r.Slots
	}
	return len(r.Order)
}

func position(r *Round, a address) int {
	v := r.posOf.Get(a.String())
	if v == nil {
		return -1
	}
	return v.(int)
}
