package emberguild

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nym-emberguild001/guildrules"
)

// EnlistProfile registers or updates a patron/artisan profile in the tavern ledger.
func EnlistProfile(cur realm, handle, specialty, bio string) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required")
	}
	caller := cur.Previous().Address()
	h := cleanText(handle, 32)
	if len(h) < 2 {
		panic("emberguild: handle must be 2..32 characters")
	}
	p := getOrCreateProfile(caller)
	p.Handle = h
	sp := cleanText(specialty, 32)
	if sp != "" {
		p.Specialty = sp
	}
	b := cleanText(bio, 140)
	if b != "" {
		p.Bio = b
	}
	chain.Emit("ProfileEnlisted", "addr", caller.String(), "handle", p.Handle)
}

// PostQuest locks attached ugnot inside the realm escrow vault and opens a bounty.
func PostQuest(cur realm, title, category, summary, criteria string) uint64 {
	// Paired direct-EOA + OriginSend guard prevents maketx-run phantom payments.
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required for escrow deposit")
	}
	patron := cur.Previous().Address()
	reward := unsafe.OriginSend().AmountOf("ugnot")
	if reason := guildrules.ValidateBountySpec(title, category, criteria, reward); reason != "" {
		panic("emberguild: " + reason)
	}
	id := uint64(len(quests) + 1)
	h := runtime.ChainHeight()
	q := &Quest{
		ID:            id,
		Patron:        patron,
		Title:         cleanText(title, 96),
		Category:      category,
		Summary:       cleanText(summary, 240),
		Criteria:      cleanText(criteria, 360),
		RewardUgnot:   reward,
		Status:        StatusOpen,
		CreatedHeight: h,
		UpdatedHeight: h,
	}
	quests = append(quests, q)
	totalEscrowed += reward
	p := getOrCreateProfile(patron)
	p.QuestsPosted++
	p.SponsoredUgnot += reward
	chain.Emit("QuestPosted", "id", strconv.FormatUint(id, 10), "patron", patron.String(), "reward", strconv.FormatInt(reward, 10))
	return id
}

// ClaimQuest assigns an OPEN bounty to an adventurer with an implementation pitch.
func ClaimQuest(cur realm, questID uint64, pitch string) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required")
	}
	hunter := cur.Previous().Address()
	q := findQuest(questID)
	if q.Status != StatusOpen {
		panic("emberguild: quest is not OPEN")
	}
	if q.Patron == hunter {
		panic("emberguild: patron cannot self-claim own bounty")
	}
	pt := cleanText(pitch, 220)
	if len(pt) < 4 {
		panic("emberguild: claim pitch must be at least 4 chars")
	}
	q.Hunter = hunter
	q.Pitch = pt
	q.Status = StatusClaimed
	q.UpdatedHeight = runtime.ChainHeight()
	getOrCreateProfile(hunter)
	chain.Emit("QuestClaimed", "id", strconv.FormatUint(questID, 10), "hunter", hunter.String())
}

// SubmitDelivery records the builder's proof URI and summary for patron review.
func SubmitDelivery(cur realm, questID uint64, deliverableURI, proofSummary string) {
	if !cur.Previous().IsUserCall() {
		panic("emberguild: direct EOA call required")
	}
	caller := cur.Previous().Address()
	q := findQuest(questID)
	if q.Status != StatusClaimed && q.Status != StatusSubmitted {
		panic("emberguild: quest must be CLAIMED or SUBMITTED")
	}
	if q.Hunter != caller {
		panic("emberguild: only assigned hunter can submit delivery")
	}
	uri := cleanText(deliverableURI, 200)
	if len(uri) < 6 {
		panic("emberguild: deliverable URI too short")
	}
	q.DeliverableURI = uri
	q.ProofSummary = cleanText(proofSummary, 240)
	q.Status = StatusSubmitted
	q.UpdatedHeight = runtime.ChainHeight()
	chain.Emit("DeliverySubmitted", "id", strconv.FormatUint(questID, 10), "uri", uri)
}
