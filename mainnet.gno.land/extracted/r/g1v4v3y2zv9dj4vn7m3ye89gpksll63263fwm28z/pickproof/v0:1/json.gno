package pickproof

import (
	"chain"
	"strconv"
	"strings"
)

const (
	realmPath = "gno.land/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/pickproof/v0"
	pagePath  = "/r/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/pickproof/v0"

	// drand evmnet, the network r/drand verifies (bls-bn254-unchained-on-g1).
	drandChainHash = "04f1e9062b8a81f848fded9c12306733282b2727ecced50032187751166ec8c3"
)

// RoundJSON returns the full public record of a round: rules, frozen entries,
// randomness data, order and claim states. The web app and the verifiers read
// this.
func RoundJSON(id string) string {
	r := mustGet(id)
	var b strings.Builder
	b.WriteString("{")
	str(&b, "id", r.ID, true)
	str(&b, "realm", chain.PackageAddress(realmPath).String(), false)
	str(&b, "title", r.Title, false)
	str(&b, "description", r.Description, false)
	str(&b, "category", r.Category, false)
	str(&b, "eligibility", r.Eligibility, false)
	str(&b, "organiser", r.Organiser.String(), false)
	str(&b, "state", r.State.String(), false)
	str(&b, "cancelReason", r.CancelReason, false)
	num(&b, "slots", int64(r.Slots))
	num(&b, "minEntries", int64(r.MinEntries))
	num(&b, "deposit", r.Deposit)
	num(&b, "createdAt", r.CreatedAt)
	num(&b, "regEnd", r.RegEnd)
	num(&b, "claimWindow", r.ClaimWindow)
	num(&b, "closedAt", r.ClosedAt)
	num(&b, "drawnAt", r.DrawnAt)
	num(&b, "deadline", r.Deadline)
	num(&b, "finishedAt", r.FinishedAt)
	num(&b, "claimed", int64(r.Claimed))
	num(&b, "batch", int64(r.Batch))
	num(&b, "forfeitPot", r.ForfeitPot)
	num(&b, "bonusShare", r.BonusShare)
	str(&b, "entriesHash", r.EntriesHash, false)
	b.WriteString(`,"needsDraw":` + strconv.FormatBool(r.NeedsDraw))
	str(&b, "randomnessSource", "drand evmnet (BLS on BN254), verified on-chain by r/drand", false)
	str(&b, "drandChainHash", drandChainHash, false)
	str(&b, "requestId", r.RequestID, false)
	b.WriteString(`,"drandRound":` + strconv.FormatUint(r.DrandRound, 10))
	str(&b, "randomness", r.Randomness, false)
	str(&b, "seed", r.Seed, false)
	b.WriteString(`,"entries":` + addrList(r.Entries))
	b.WriteString(`,"enteredAt":` + intList64(r.EnteredAt))
	b.WriteString(`,"order":` + addrList(r.Order))
	b.WriteString(`,"slotStates":[`)
	for p := range r.SlotState {
		if p > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(slotWord(r.SlotState[p])))
	}
	b.WriteString(`],"offerBatch":` + intList(r.OfferBatch))
	b.WriteString("}")
	return b.String()
}

// RoundsJSON lists rounds newest first: offset skips that many, limit caps
// the count (at most 50).
func RoundsJSON(offset, limit int) string {
	if limit < 1 || limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	var b strings.Builder
	b.WriteString(`{"total":` + strconv.Itoa(rounds.Size()) + `,"rounds":[`)
	n := 0
	rounds.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		r := v.(*Round)
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString("{")
		str(&b, "id", r.ID, true)
		str(&b, "title", r.Title, false)
		str(&b, "category", r.Category, false)
		str(&b, "organiser", r.Organiser.String(), false)
		str(&b, "state", r.State.String(), false)
		num(&b, "slots", int64(r.Slots))
		num(&b, "entries", int64(len(r.Entries)))
		num(&b, "deposit", r.Deposit)
		num(&b, "regEnd", r.RegEnd)
		num(&b, "deadline", r.Deadline)
		b.WriteString("}")
		n++
		return false
	})
	b.WriteString("]}")
	return b.String()
}

// EntriesOfJSON lists every round addr entered, with its status in each.
func EntriesOfJSON(addr address) string {
	var b strings.Builder
	b.WriteString("[")
	v := byUser.Get(addr.String())
	if v != nil {
		for i, id := range v.(*userIndex).RoundIDs {
			r := mustGet(id)
			if i > 0 {
				b.WriteString(",")
			}
			p := position(r, addr)
			slot := ""
			if p >= 0 && p < len(r.SlotState) {
				slot = slotWord(r.SlotState[p])
			}
			b.WriteString("{")
			str(&b, "id", r.ID, true)
			str(&b, "title", r.Title, false)
			str(&b, "state", r.State.String(), false)
			num(&b, "position", int64(p+1)) // 0 = no position yet
			str(&b, "slot", slot, false)
			num(&b, "deadline", r.Deadline)
			num(&b, "owed", Owed(r.ID, addr))
			b.WriteString(`,"withdrawn":` + strconv.FormatBool(r.withdrawn.Has(addr.String())))
			b.WriteString("}")
		}
	}
	b.WriteString("]")
	return b.String()
}

// RoundCount returns how many rounds exist (ids run 1..RoundCount).
func RoundCount() int {
	return lastID
}

func str(b *strings.Builder, k, v string, first bool) {
	if !first {
		b.WriteString(",")
	}
	b.WriteString(strconv.Quote(k) + ":" + jsonString(v))
}

func num(b *strings.Builder, k string, v int64) {
	b.WriteString("," + strconv.Quote(k) + ":" + strconv.FormatInt(v, 10))
}

// jsonString quotes s as a JSON string. strconv.Quote is not enough on its
// own: Go escapes like \x07 are not valid JSON, so control characters are
// written as \u00XX. Inputs are already cleaned, this is defence in depth.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteString(`"`)
	for _, c := range s {
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c < 0x20:
			h := "0123456789abcdef"
			b.WriteString(`\u00`)
			b.WriteByte(h[c>>4])
			b.WriteByte(h[c&15])
		default:
			b.WriteRune(c)
		}
	}
	b.WriteString(`"`)
	return b.String()
}

func addrList(list []address) string {
	var b strings.Builder
	b.WriteString("[")
	for i, a := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonString(a.String()))
	}
	b.WriteString("]")
	return b.String()
}

func intList(list []int) string {
	var b strings.Builder
	b.WriteString("[")
	for i, v := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Itoa(v))
	}
	b.WriteString("]")
	return b.String()
}

func intList64(list []int64) string {
	var b strings.Builder
	b.WriteString("[")
	for i, v := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.FormatInt(v, 10))
	}
	b.WriteString("]")
	return b.String()
}
