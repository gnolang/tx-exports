package parley

import (
	"strings"
)

// The functions in this file only read. They return plain values or text,
// never a reference into this realm's state.

// Count is the number of requests ever posted.
func Count() uint64 { return lastID }

// Books reports what this realm has locked in requests, what it owes in
// credits, and what its address really holds. The address must always hold
// at least held + owed.
func Books() (heldInRequests, owedInCredits, realBalance int64) {
	return held, owed, balance()
}

// CreditOf is what addr can withdraw right now.
func CreditOf(addr address) int64 { return creditOf(addr) }

// Completed is how many deals addr has finished, as payer or payee.
func Completed(addr address) int { return completedOf(addr) }

// StatusOf returns the status of a request as a word.
func StatusOf(id uint64) string { return statusNames[mustRequest(id).status] }

// Phase says what a request is waiting for right now.
func Phase(id uint64) string { return phase(mustRequest(id), now()) }

func phase(r *request, t int64) string {
	switch r.status {
	case StatusOpen:
		switch {
		case t < r.offerEnd:
			return "taking offers"
		case canClose(r, t) && r.nHanded == len(r.offers):
			return "waiting for the owner to close"
		case t < r.handEnd:
			return "handing over offers"
		case t < r.proofEnd:
			return "waiting for the owner to close"
		default:
			return "owner is late; anyone can expire it"
		}
	case StatusMatched:
		if t < r.fundEnd {
			return "waiting for the payer to fund"
		}
		return "payer is late; anyone can default it"
	case StatusFunded:
		if r.byDelivery() {
			if t < r.confirmEnd {
				return "waiting for the winner to deliver"
			}
			return "winner is late; anyone can default it"
		}
		if t < r.confirmEnd {
			return "waiting for the payer to release"
		}
		return "payee can claim"
	}
	return statusNames[r.status]
}

func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString("\\\"")
		case c == '\\':
			b.WriteString("\\\\")
		case c == '\n':
			b.WriteString("\\n")
		case c == '\r':
			b.WriteString("\\r")
		case c == '\t':
			b.WriteString("\\t")
		case c < 0x20:
			const hexDigits = "0123456789abcdef"
			b.WriteString("\\u00")
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func boolWord(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// RequestJSON returns one request as JSON, for websites and tools.
func RequestJSON(id uint64) string {
	r := mustRequest(id)
	t := now()
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + utoa(r.id))
	b.WriteString(`,"owner":` + jsonString(r.owner.String()))
	b.WriteString(`,"kind":` + jsonString(r.kind))
	b.WriteString(`,"title":` + jsonString(r.title))
	b.WriteString(`,"details":` + jsonString(r.details))
	b.WriteString(`,"direction":` + itoa(int64(r.direction)))
	b.WriteString(`,"sealed":` + jsonString(r.sealed))
	b.WriteString(`,"ownerKey":` + jsonString(r.ownerKey))
	b.WriteString(`,"privacyRule":` + jsonString(r.privacyRule))
	b.WriteString(`,"offerRules":[`)
	for i, p := range r.offerRules {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonString(p))
	}
	b.WriteString("]")
	b.WriteString(`,"ownerDeposit":` + itoa(r.ownerDeposit))
	b.WriteString(`,"offerDeposit":` + itoa(r.offerDeposit))
	b.WriteString(`,"postedAt":` + itoa(r.postedAt))
	b.WriteString(`,"offerEnd":` + itoa(r.offerEnd))
	b.WriteString(`,"handEnd":` + itoa(r.handEnd))
	b.WriteString(`,"proofEnd":` + itoa(r.proofEnd))
	b.WriteString(`,"fundEnd":` + itoa(r.fundEnd))
	b.WriteString(`,"confirmEnd":` + itoa(r.confirmEnd))
	b.WriteString(`,"now":` + itoa(t))
	b.WriteString(`,"status":` + jsonString(statusNames[r.status]))
	b.WriteString(`,"phase":` + jsonString(phase(r, t)))
	b.WriteString(`,"offers":` + itoa(int64(len(r.offers))))
	b.WriteString(`,"handed":` + itoa(int64(r.nHanded)))
	b.WriteString(`,"winner":` + itoa(int64(r.winner)))
	b.WriteString(`,"amount":` + itoa(r.amount))
	b.WriteString(`,"payment":` + itoa(r.payment))
	b.WriteString(`,"token":` + jsonString(r.token))
	b.WriteString(`,"tokenAmount":` + itoa(r.tokenAmount))
	b.WriteString(`,"tokensHeld":` + itoa(r.tokensHeld))
	b.WriteString("}")
	return b.String()
}

// OffersJSON returns the offers on a request as a JSON list, in the order
// they were sent. It never holds an amount: an offer's amount is only in its
// locked copy, which the owner alone can read.
func OffersJSON(id uint64) string {
	r := mustRequest(id)
	var b strings.Builder
	b.WriteString("[")
	for i, o := range r.offers {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"index":` + itoa(int64(i)))
		b.WriteString(`,"filler":` + jsonString(o.filler.String()))
		b.WriteString(`,"seal":` + jsonString(o.seal))
		b.WriteString(`,"handed":` + boolWord(o.handed))
		b.WriteString(`,"locked":` + jsonString(o.locked))
		b.WriteString(`,"deposit":` + itoa(o.deposit))
		b.WriteString("}")
	}
	b.WriteString("]")
	return b.String()
}

// HandOverContext returns the value filler's hand-over proof for this
// request must be bound to.
func HandOverContext(id uint64, filler address) string {
	return handOverContext(mustRequest(id).id, filler)
}

// ClosingInputs returns what the owner needs, besides their own secret and
// the locked copies in OffersJSON, to make the closing proof: the sealed
// limit, the direction, the context the proof must be bound to, and the
// seal in every offer slot exactly as the privacy rule will be given them.
// It panics if no offer is handed over.
func ClosingInputs(id uint64) string {
	r := mustRequest(id)
	if r.nHanded == 0 {
		panic("no offer is handed over")
	}
	seals := strings.Split(r.seals(), ",")
	var b strings.Builder
	b.WriteString(`{"direction":` + itoa(int64(r.direction)))
	b.WriteString(`,"sealed":` + jsonString(r.sealed))
	b.WriteString(`,"context":` + jsonString(closeContext(r.id)))
	b.WriteString(`,"seals":[`)
	for i, s := range seals {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonString(s))
	}
	b.WriteString("]}")
	return b.String()
}
