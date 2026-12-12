package parley

import (
	"chain"
	"time"
	"unicode/utf8"

	"gno.land/r/nt/grc20reg/v0"
)

func now() int64 { return time.Now().Unix() }

// cleanText reports whether s is valid UTF-8 with no control characters.
// Newlines are allowed only when allowNewline is set.
func cleanText(s string, allowNewline bool) bool {
	if !utf8.ValidString(s) {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\n' && allowNewline {
			continue
		}
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

func validKind(k string) bool {
	for _, v := range kinds {
		if v == k {
			return true
		}
	}
	return false
}

// Post opens a request and returns its id.
//
// The call must carry exactly ownerDeposit ugnot. The deposit comes back
// when the request ends, unless the owner fails to close it in time or
// fails to fund a deal they won.
//
//	kind          one of: job, swap, supplies, computing, other
//	direction     Paying (0) or Receiving (1)
//	sealed        the sealed limit, in the form the privacy rule expects (hex)
//	ownerKey      the key offers will be locked to, in the form the privacy
//	              rule expects (hex)
//	privacyRule   realm path of a registered privacy rule
//	offerRules    realm paths of registered offer rules, comma separated, or ""
//	offerWindow   how long offers are taken, in seconds
//	step          length of each later window (handing over, proof, funding,
//	              confirming), in seconds
//	ownerDeposit  the owner's deposit, in ugnot
//	offerDeposit  the deposit each offer must carry, in ugnot
//	token         for a swap that moves a token: its name in the token
//	              registry; otherwise ""
//	tokenAmount   how much of the token changes hands, in its smallest
//	              unit; 0 with no token
//
// A swap that names a token settles in one step, with no trust between the
// two sides:
//
//   - Paying: the owner pays ugnot for the token. After closing, the owner
//     locks the payment with Fund, and the winner brings the token with
//     Deliver, which pays the winner in the same step.
//   - Receiving: the owner sells the token for ugnot. The owner's tokens
//     are locked here by this call, so the owner must first approve this
//     realm's address for tokenAmount. After closing, the winner's Fund
//     pays the owner and hands the winner the tokens in the same step.
func Post(cur realm, kind, title, details string, direction int, sealed, ownerKey, privacyRule, offerRuleList string, offerWindow, step, ownerDeposit, offerDeposit int64, token string, tokenAmount int64) uint64 {
	enter()
	caller := cur.Previous()

	if !validKind(kind) {
		panic("unknown kind")
	}
	if len(title) == 0 || len(title) > MaxTitle || !cleanText(title, false) {
		panic("title must be 1 to 80 bytes of plain text")
	}
	if len(details) > MaxDetails || !cleanText(details, true) {
		panic("details must be at most 500 bytes of plain text")
	}
	if direction != Paying && direction != Receiving {
		panic("direction must be 0 (paying) or 1 (receiving)")
	}
	if len(sealed) == 0 || len(sealed) > MaxSealed || !isHex(sealed) {
		panic("sealed limit must be lowercase hex, at most 64 bytes")
	}
	if len(ownerKey) == 0 || len(ownerKey) > MaxSealed || !isHex(ownerKey) {
		panic("owner key must be lowercase hex, at most 64 bytes")
	}
	if !privacyRules.Has(privacyRule) {
		panic("unknown privacy rule")
	}
	rules := splitRules(offerRuleList)
	for _, p := range rules {
		if !offerRules.Has(p) {
			panic("unknown offer rule: " + p)
		}
	}
	if offerWindow < MinWindow || offerWindow > MaxOfferWindow {
		panic("offer window out of range")
	}
	if step < MinWindow || step > MaxStepWindow {
		panic("step window out of range")
	}
	if ownerDeposit < MinOwnerDeposit || ownerDeposit > MaxDeposit {
		panic("owner deposit out of range")
	}
	if offerDeposit < MinOfferDeposit || offerDeposit > MaxDeposit {
		panic("offer deposit out of range")
	}
	if token == "" {
		if tokenAmount != 0 {
			panic("a token amount needs a token")
		}
	} else {
		if kind != "swap" {
			panic("only a swap can name a token")
		}
		if len(token) > MaxToken || grc20reg.Get(token) == nil {
			panic("unknown token")
		}
		if tokenAmount <= 0 || tokenAmount > MaxAmount {
			panic("token amount out of range")
		}
	}
	// Another realm's code runs here, before anything is changed.
	q := PostQuery{Owner: caller.Address(), Direction: direction, Sealed: sealed, OwnerKey: ownerKey}
	if !askPost(privacyRule, q) {
		panic("the privacy rule refused this sealed limit or owner key")
	}

	checkExact(caller.IsUserCall(), ownerDeposit)
	var tokensHeld int64
	if token != "" && direction == Receiving {
		// The owner is selling the token: lock it now, so the winner's
		// payment can never be left waiting for it. This is the last thing
		// that can fail, and it comes before any of this realm's own books
		// are touched.
		pullTokens(0, cur, token, caller.Address(), tokenAmount)
		tokensHeld = tokenAmount
	}
	held += ownerDeposit

	lastID++
	t := now()
	r := &request{
		id:           lastID,
		owner:        caller.Address(),
		kind:         kind,
		title:        title,
		details:      details,
		direction:    direction,
		sealed:       sealed,
		ownerKey:     ownerKey,
		privacyRule:  privacyRule,
		offerRules:   rules,
		ownerDeposit: ownerDeposit,
		offerDeposit: offerDeposit,
		step:         step,
		postedAt:     t,
		offerEnd:     t + offerWindow,
		handEnd:      t + offerWindow + step,
		proofEnd:     t + offerWindow + 2*step,
		status:       StatusOpen,
		winner:       -1,
		token:        token,
		tokenAmount:  tokenAmount,
		tokensHeld:   tokensHeld,
	}
	requests.Set(key(r.id), r)
	chain.Emit("RequestPosted", "id", utoa(r.id), "owner", r.owner.String(), "kind", kind)
	return r.id
}

// Cancel closes a request that has no offers yet and returns the owner's
// deposit. Only the owner can cancel, and only while offers are being taken.
func Cancel(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if cur.Previous().Address() != r.owner {
		panic("only the owner can cancel")
	}
	if r.status != StatusOpen {
		panic("request is not open")
	}
	if len(r.offers) != 0 {
		panic("a request with offers cannot be cancelled")
	}
	if now() >= r.offerEnd {
		panic("the offer window is over; close the request instead")
	}
	dep := r.ownerDeposit
	r.ownerDeposit = 0
	credit(r.owner, dep)
	returnTokens(r)
	r.status = StatusCancelled
	chain.Emit("RequestCancelled", "id", utoa(id))
}

// Offer sends one sealed offer on a request. seal is the caller's sealed
// offer, in the form the request's privacy rule expects. The call must carry
// exactly the request's offer deposit.
//
// Nothing is checked about the seal here. A filler who sends a seal they
// cannot later hand over a locked copy for loses their deposit.
func Offer(cur realm, id uint64, seal string) {
	enter()
	caller := cur.Previous()
	filler := caller.Address()
	r := mustRequest(id)

	if r.status != StatusOpen || now() >= r.offerEnd {
		panic("offers are closed")
	}
	if filler == r.owner {
		panic("the owner cannot offer on their own request")
	}
	if _, o := r.offerOf(filler); o != nil {
		panic("one offer per person")
	}
	if len(r.offers) >= MaxOffers {
		panic("this request has the most offers it can take")
	}
	if len(seal) == 0 || len(seal) > MaxSealed || !isHex(seal) {
		panic("seal must be lowercase hex, at most 64 bytes")
	}
	// Other realms' code runs here, before anything is changed.
	if !askOfferRules(r, filler) {
		panic("an offer rule refused this offer")
	}

	takeExact(caller.IsUserCall(), r.offerDeposit)
	r.offers = append(r.offers, &offer{filler: filler, seal: seal, deposit: r.offerDeposit})
	chain.Emit("OfferSent", "id", utoa(id), "filler", filler.String())
}

// HandOver gives the owner the caller's offer, locked so that only the owner
// can read it. locked is the locked copy and proof shows that it holds what
// is behind the seal the caller sent; the request's privacy rule checks it.
//
// The offer itself is not shown to anyone else, now or later.
func HandOver(cur realm, id uint64, locked, proof string) {
	enter()
	refuseCoins()
	filler := cur.Previous().Address()
	r := mustRequest(id)
	t := now()

	if r.status != StatusOpen || t < r.offerEnd || t >= r.handEnd {
		panic("offers cannot be handed over now")
	}
	_, o := r.offerOf(filler)
	if o == nil {
		panic("you have no offer on this request")
	}
	if o.handed {
		panic("offer already handed over")
	}
	if len(locked) == 0 || len(locked) > MaxLocked || !isHex(locked) {
		panic("locked copy must be lowercase hex, at most 256 bytes")
	}
	if len(proof) > MaxProof || !isHex(proof) {
		panic("proof must be lowercase hex")
	}
	q := HandOverQuery{
		RequestID: r.id,
		Filler:    filler,
		OwnerKey:  r.ownerKey,
		Seal:      o.seal,
		Locked:    locked,
		Context:   handOverContext(r.id, filler),
		Proof:     proof,
	}
	// Another realm's code runs here, before anything is changed.
	if !askHandOver(r, q) {
		panic("the privacy rule did not accept the proof")
	}
	o.handed = true
	o.locked = locked
	r.nHanded++
	chain.Emit("OfferHandedOver", "id", utoa(id), "filler", filler.String())
}

// canClose reports whether the owner may close now: after the hand-over
// window, or earlier once every offer has been handed over.
func canClose(r *request, t int64) bool {
	if t >= r.proofEnd {
		return false
	}
	if t >= r.handEnd {
		return true
	}
	return t >= r.offerEnd && r.nHanded == len(r.offers)
}

// Close ends the offer stage. Only the owner can call it.
//
// If no offer was handed over, no proof is needed and the request ends with
// no offers. Otherwise the owner makes one claim about the handed-over
// offers, and the request's privacy rule must accept proof for it:
//
//   - meets = true: the best offer is the one in slot winner (counting from
//     0 in the order offers were sent), its amount is amount, and it meets
//     the sealed limit. That filler wins, and amount becomes public.
//   - meets = false: the best offer does not meet the sealed limit, so no
//     offer does. winner and amount must both be 0, and nothing is shown.
//
// No other offer is opened, in either case.
func Close(cur realm, id uint64, meets bool, winner int, amount int64, proof string) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	t := now()

	if cur.Previous().Address() != r.owner {
		panic("only the owner can close")
	}
	if r.status != StatusOpen {
		panic("request is not open")
	}
	if !canClose(r, t) {
		panic("the request cannot be closed now")
	}
	if r.nHanded == 0 {
		endWithNoOffers(r)
		return
	}
	if len(proof) > MaxProof || !isHex(proof) {
		panic("proof must be lowercase hex")
	}
	if meets {
		if winner < 0 || winner >= len(r.offers) || !r.offers[winner].handed {
			panic("the winner must be an offer that was handed over")
		}
		if amount <= 0 || amount > MaxAmount {
			panic("amount out of range")
		}
	} else if winner != 0 || amount != 0 {
		panic("with no deal, winner and amount must be 0")
	}

	q := CloseQuery{
		RequestID: r.id,
		Sealed:    r.sealed,
		Direction: r.direction,
		Seals:     r.seals(),
		Context:   closeContext(r.id),
		Meets:     meets,
		Winner:    winner,
		Amount:    amount,
		Proof:     proof,
	}
	// Another realm's code runs here, before anything is changed.
	if !askClose(r, q) {
		panic("the privacy rule did not accept the proof")
	}

	// Offers that were never handed over lose their deposit to the owner.
	// Handed-over offers that did not win get theirs back now.
	for i, o := range r.offers {
		dep := o.deposit
		if dep == 0 {
			continue
		}
		if !o.handed {
			o.deposit = 0
			credit(r.owner, dep)
		} else if !meets || i != winner {
			o.deposit = 0
			credit(o.filler, dep)
		}
	}

	if !meets {
		dep := r.ownerDeposit
		r.ownerDeposit = 0
		credit(r.owner, dep)
		returnTokens(r)
		r.status = StatusNoDeal
		chain.Emit("RequestClosed", "id", utoa(id), "result", "no deal")
		return
	}

	r.winner = winner
	r.amount = amount
	r.fundEnd = t + r.step
	r.status = StatusMatched
	chain.Emit("RequestClosed", "id", utoa(id), "result", "matched",
		"winner", r.offers[winner].filler.String(), "amount", itoa(r.amount))
}

// endWithNoOffers ends a request on which no offer was handed over. The
// owner's deposit comes back, and the deposit of every offer that was not
// handed over goes to the owner.
func endWithNoOffers(r *request) {
	total := r.ownerDeposit
	r.ownerDeposit = 0
	for _, o := range r.offers {
		total += o.deposit
		o.deposit = 0
	}
	credit(r.owner, total)
	returnTokens(r)
	r.status = StatusNoOffers
	chain.Emit("RequestClosed", "id", utoa(r.id), "result", "no offers")
}

// Expire ends a request whose owner did not close it in time. Anyone can
// call it once the proof window is over.
//
// The owner's deposit, and the deposit of every offer that was not handed
// over, is shared equally among the fillers who handed theirs over. Any
// remainder goes to the earliest of them.
func Expire(cur realm, id uint64) {
	enter()
	refuseCoins()
	r := mustRequest(id)
	if r.status != StatusOpen {
		panic("request is not open")
	}
	if now() < r.proofEnd {
		panic("the owner still has time to close")
	}
	if r.nHanded == 0 {
		endWithNoOffers(r)
		return
	}

	pool := r.ownerDeposit
	r.ownerDeposit = 0
	for _, o := range r.offers {
		if !o.handed {
			pool += o.deposit
			o.deposit = 0
		}
	}
	share := pool / int64(r.nHanded)
	extra := pool % int64(r.nHanded)
	for _, o := range r.offers {
		if !o.handed {
			continue
		}
		pay := o.deposit + share + extra
		extra = 0
		o.deposit = 0
		credit(o.filler, pay)
	}
	// The owner loses the deposit for not closing, not the tokens.
	returnTokens(r)
	r.status = StatusExpired
	chain.Emit("RequestExpired", "id", utoa(id))
}
