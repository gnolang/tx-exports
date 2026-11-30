package guildhall

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/nym-ololade001/guild/v1"
)

// JSON read API for the web app and agents. Every function is non-crossing
// and returns a JSON document built by hand (gno has no encoding/json);
// jesc keeps the output valid UTF-8 JSON for any user-supplied string.
//
// Conventions:
//   - all ugnot amounts and block heights are JSON strings (never risk
//     floating point above 2^53);
//   - ids and counts are JSON numbers;
//   - an unknown quest id yields the literal "null".

// TotalsJSON reports board-level counters.
func TotalsJSON() string {
	return "{\"size\":" + strconv.Itoa(quests.Size()) +
		",\"escrow\":\"" + strconv.FormatInt(escrowTotal, 10) +
		"\",\"paid\":\"" + strconv.FormatInt(paidTotal, 10) +
		"\",\"height\":\"" + strconv.FormatInt(runtime.ChainHeight(), 10) + "\"}"
}

// QuestJSON renders one quest, or "null" when the id does not exist.
func QuestJSON(id uint64) string {
	q, ok := quests.Get(questKey(id)).(quest)
	if !ok || q == nil {
		return "null"
	}
	return questJSON(q, runtime.ChainHeight())
}

// QuestsJSON renders quests in the id range [from, to] clamped to
// [1, size], at most 50 per call, as a JSON array.
func QuestsJSON(from, to uint64) string {
	size := uint64(questSeq)
	if from < 1 {
		from = 1
	}
	if to > size {
		to = size
	}
	if to > from+49 {
		to = from + 49
	}
	var b strings.Builder
	b.WriteByte('[')
	if from <= to && size > 0 {
		h := runtime.ChainHeight()
		first := true
		for id := from; id <= to; id++ {
			if q, ok := quests.Get(questKey(id)).(quest); ok && q != nil {
				if !first {
					b.WriteByte(',')
				}
				b.WriteString(questJSON(q, h))
				first = false
			}
		}
	}
	b.WriteByte(']')
	return b.String()
}

// ActiveJSON lists the ids of quests that still escrow GNOT.
func ActiveJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	active.Iterate("", "", func(key string, _ any) bool {
		if !first {
			b.WriteByte(',')
		}
		b.WriteString(strings.TrimLeft(key, "0"))
		first = false
		return false
	})
	b.WriteByte(']')
	return b.String()
}

// ProfileJSON renders an address's board activity; a zero profile when the
// address has none.
func ProfileJSON(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "null"
	}
	var posted, paid, accepted, autoAccepted, splits int
	var earned, spent int64
	var postedIDs, paidIDs []uint64
	if p := findProfile(a); p != nil {
		posted, paid, accepted, autoAccepted, splits = p.Posted, p.Paid, p.Accepted, p.AutoAccepted, p.Splits
		earned, spent = p.Earned, p.Spent
		postedIDs, paidIDs = p.PostedIDs, p.PaidIDs
	}
	return "{\"address\":\"" + a.String() +
		"\",\"posted\":" + strconv.Itoa(posted) +
		",\"paid\":" + strconv.Itoa(paid) +
		",\"accepted\":" + strconv.Itoa(accepted) +
		",\"auto_accepted\":" + strconv.Itoa(autoAccepted) +
		",\"splits\":" + strconv.Itoa(splits) +
		",\"earned\":\"" + strconv.FormatInt(earned, 10) +
		"\",\"spent\":\"" + strconv.FormatInt(spent, 10) +
		"\",\"posted_ids\":" + idsJSON(postedIDs) +
		",\"paid_ids\":" + idsJSON(paidIDs) + "}"
}

func questJSON(q quest, h int64) string {
	var b strings.Builder
	b.WriteString("{\"id\":")
	b.WriteString(strconv.FormatUint(q.ID(), 10))
	b.WriteString(",\"kind\":\"" + q.Kind().String() + "\"")
	b.WriteString(",\"phase\":\"" + q.Phase(h) + "\"")
	b.WriteString(",\"title\":" + jesc(q.Title()))
	b.WriteString(",\"spec\":" + jesc(q.Spec()))
	b.WriteString(",\"poster\":\"" + q.Poster().String() + "\"")
	b.WriteString(",\"review\":\"" + strconv.FormatInt(q.ReviewBlocks(), 10) + "\"")
	b.WriteString(",\"deadline\":\"" + strconv.FormatInt(q.Deadline(), 10) + "\"")
	b.WriteString(",\"escrowed\":\"" + strconv.FormatInt(q.Escrowed(), 10) + "\"")
	switch qq := q.(type) {
	case *guild.SlotsQuest:
		b.WriteString(",\"total\":\"" + strconv.FormatInt(qq.Total(), 10) + "\"")
		b.WriteString(",\"share\":\"" + strconv.FormatInt(qq.Share(), 10) + "\"")
		b.WriteString(",\"lease\":\"" + strconv.FormatInt(qq.LeaseBlocks(), 10) + "\"")
		b.WriteString(",\"closed\":" + boolJSON(qq.Closed()))
		b.WriteString(",\"slot_count\":" + strconv.Itoa(qq.SlotCount()))
		b.WriteString(",\"slots\":[")
		for i := 0; i < qq.SlotCount(); i++ {
			if i > 0 {
				b.WriteByte(',')
			}
			s := qq.Slot(i)
			b.WriteString("{\"idx\":" + strconv.Itoa(i))
			b.WriteString(",\"status\":\"" + slotStatusAt(s, h) + "\"")
			if s.Worker.IsValid() {
				b.WriteString(",\"worker\":\"" + s.Worker.String() + "\"")
			}
			b.WriteString(",\"lease_end\":\"" + strconv.FormatInt(s.LeaseEnd, 10) + "\"")
			b.WriteString(",\"proof\":" + jesc(s.ProofURL))
			b.WriteString(",\"note\":" + jesc(s.Note))
			b.WriteString(",\"submitted_at\":\"" + strconv.FormatInt(s.SubmittedAt, 10) + "\"")
			b.WriteString(",\"auto\":" + boolJSON(s.AutoPaid) + "}")
		}
		b.WriteString("]")
	case *guild.ContestQuest:
		b.WriteString(",\"reward\":\"" + strconv.FormatInt(qq.Reward(), 10) + "\"")
		b.WriteString(",\"max_entries\":" + strconv.Itoa(qq.MaxEntries()))
		b.WriteString(",\"judge_end\":\"" + strconv.FormatInt(qq.JudgeEnd(), 10) + "\"")
		b.WriteString(",\"state\":\"" + qq.State().String() + "\"")
		b.WriteString(",\"winner\":" + strconv.Itoa(qq.Winner()))
		b.WriteString(",\"entries\":[")
		for i := 0; i < qq.EntryCount(); i++ {
			if i > 0 {
				b.WriteByte(',')
			}
			e := qq.Entry(i)
			b.WriteString("{\"idx\":" + strconv.Itoa(i))
			b.WriteString(",\"worker\":\"" + e.Worker.String() + "\"")
			b.WriteString(",\"proof\":" + jesc(e.ProofURL))
			b.WriteString(",\"note\":" + jesc(e.Note))
			b.WriteString(",\"height\":\"" + strconv.FormatInt(e.Height, 10) + "\"")
			b.WriteString(",\"disqualified\":" + boolJSON(e.Disqualified))
			b.WriteString(",\"reason\":" + jesc(e.Reason) + "}")
		}
		b.WriteString("]")
	}
	b.WriteString(",\"history\":[")
	for i, e := range q.History() {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString("{\"height\":\"" + strconv.FormatInt(e.Height, 10) + "\"")
		b.WriteString(",\"actor\":\"" + e.Actor.String() + "\"")
		b.WriteString(",\"action\":" + jesc(e.Action))
		b.WriteString(",\"detail\":" + jesc(e.Detail) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

// slotStatusAt mirrors slot.StatusAt on the copied view (lapsed claims
// read "free").
func slotStatusAt(s guild.SlotView, h int64) string {
	if s.Status == guild.SlotClaimed && h > s.LeaseEnd {
		return "free"
	}
	return s.Status.String()
}

func boolJSON(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// jesc renders s as a JSON string literal: quote and backslash are
// escaped, control bytes become \u00XX, and every byte >=0x80 passes
// through unchanged so UTF-8 stays readable.
func jesc(s string) string {
	const hexdigits = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20:
			b.WriteString("\\u00")
			b.WriteByte(hexdigits[c>>4])
			b.WriteByte(hexdigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func idsJSON(ids []uint64) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, id := range ids {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatUint(id, 10))
	}
	b.WriteByte(']')
	return b.String()
}
