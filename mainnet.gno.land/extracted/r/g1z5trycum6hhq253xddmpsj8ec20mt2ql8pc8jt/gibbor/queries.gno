package gibbor

import (
	"strconv"
	"strings"

	"gno.land/p/g1z5trycum6hhq253xddmpsj8ec20mt2ql8pc8jt/evidence"
)

// Read-only API. These functions never write state; they are meant for
// vm/qeval (the web app, the relayer) and for other realms that want to
// build on Gibbor (e.g. an insurer, a newsroom, a DAO bounty for evidence).

// IsAnchored reports whether the SHA-256 digest of a file is anchored.
func IsAnchored(hash string) bool {
	h, ok := evidence.NormalizeHash(hash)
	if !ok {
		return false
	}
	return anchors.Has(h)
}

// AnchoredAt returns the block height and unix time at which hash was
// first anchored, and whether it was found.
func AnchoredAt(hash string) (height int64, unix int64, found bool) {
	ev, ok := getEvidence(hash)
	if !ok {
		return 0, 0, false
	}
	return ev.Height, ev.Time.Unix(), true
}

// IsGuardianOf reports whether guardian protects owner.
func IsGuardianOf(owner, guardian address) bool {
	u, ok := getUser(owner)
	return ok && u.IsGuardian(guardian)
}

// Stats returns network-wide counters.
func Stats() (totalIncidents, open, anchored, people, responses int) {
	return int(lastIncidentID), openIncidents, anchors.Size(), users.Size(), totalResponses
}

// StatsJSON returns Stats as a JSON object.
func StatsJSON() string {
	t, o, a, p, r := Stats()
	var b jsonBuilder
	b.open()
	b.num("incidents", int64(t))
	b.num("open", int64(o))
	b.num("anchored", int64(a))
	b.num("people", int64(p))
	b.num("responses", int64(r))
	wt, wr, wa, we := WalkStats()
	b.num("walks", int64(wt))
	b.num("walks_running", int64(wr))
	b.num("walks_arrived", int64(wa))
	b.num("walks_escalated", int64(we))
	b.close()
	return b.String()
}

// VerifyJSON returns the anchoring receipt of a file digest as JSON:
// {"found":true,"hash":...,"kind":...,"height":...,"time":...,...}
func VerifyJSON(hash string) string {
	var b jsonBuilder
	b.open()
	ev, ok := getEvidence(hash)
	if !ok {
		b.boolean("found", false)
		b.close()
		return b.String()
	}
	b.boolean("found", true)
	writeEvidence(&b, ev)
	b.close()
	return b.String()
}

// IncidentJSON returns an incident with its evidence and timeline as JSON.
func IncidentJSON(id string) string {
	var b jsonBuilder
	b.open()
	iid, ok := parseIncidentID(id)
	var inc *Incident
	if ok {
		inc, ok = getIncident(iid)
	}
	if !ok {
		b.boolean("found", false)
		b.close()
		return b.String()
	}
	b.boolean("found", true)
	writeIncident(&b, inc, true)
	b.close()
	return b.String()
}

// UserJSON returns a profile: guardians, relayer, incidents (newest first,
// max 20) and the people this address protects as a guardian.
func UserJSON(addr address) string {
	var b jsonBuilder
	b.open()
	b.str("address", addr.String())
	u, ok := getUser(addr)
	b.boolean("found", ok)
	if ok {
		b.str("alias", u.Alias)
		b.str("relayer", u.Relayer.String())
		b.num("active", int64(u.Active))
		b.num("notarized", int64(u.Notarized))
		b.num("walks", int64(u.Walks))
		b.key("walk")
		if w, running := currentWalk(addr); running {
			var wb jsonBuilder
			wb.open()
			writeWalk(&wb, w)
			wb.close()
			b.raw(wb.String())
		} else {
			b.raw("null")
		}
		b.key("guardians")
		b.raw("[")
		for i, g := range u.Guardians {
			if i > 0 {
				b.raw(",")
			}
			var gb jsonBuilder
			gb.open()
			gb.str("address", g.Addr.String())
			gb.str("label", g.Label)
			gb.num("since", g.Since.Unix())
			gb.close()
			b.raw(gb.String())
		}
		b.raw("]")
		b.key("incidents")
		b.raw("[")
		n := 0
		for i := len(u.Incidents) - 1; i >= 0 && n < 20; i-- {
			inc, found := getIncident(u.Incidents[i])
			if !found {
				continue
			}
			if n > 0 {
				b.raw(",")
			}
			var ib jsonBuilder
			ib.open()
			writeIncident(&ib, inc, false)
			ib.close()
			b.raw(ib.String())
			n++
		}
		b.raw("]")
	}
	b.key("protecting")
	b.raw("[")
	if v := protecting.Get(addr.String()); v != nil {
		for i, o := range v.(*addrList).list {
			if i > 0 {
				b.raw(",")
			}
			b.raw(quote(o.String()))
		}
	}
	b.raw("]")
	b.close()
	return b.String()
}

// InboxJSON returns the open incidents of everyone guardian protects.
func InboxJSON(guardian address) string {
	var b jsonBuilder
	b.raw("[")
	n := 0
	for _, inc := range inboxFor(guardian, true) {
		if n > 0 {
			b.raw(",")
		}
		var ib jsonBuilder
		ib.open()
		writeIncident(&ib, inc, false)
		ib.close()
		b.raw(ib.String())
		n++
	}
	b.raw("]")
	return b.String()
}

// RecentJSON returns the latest n incidents (max 50), newest first.
// Location and notes are included only as the owner chose to publish them.
func RecentJSON(n int) string {
	if n <= 0 || n > 50 {
		n = 10
	}
	var b jsonBuilder
	b.raw("[")
	i := 0
	incidents.ReverseIterate("", "", func(_ string, v any) bool {
		if i > 0 {
			b.raw(",")
		}
		var ib jsonBuilder
		ib.open()
		writeIncident(&ib, v.(*Incident), false)
		ib.close()
		b.raw(ib.String())
		i++
		return i >= n
	})
	b.raw("]")
	return b.String()
}

// inboxFor lists incidents of the people guardian protects, newest first.
func inboxFor(guardian address, openOnly bool) []*Incident {
	var out []*Incident
	v := protecting.Get(guardian.String())
	if v == nil {
		return out
	}
	for _, owner := range v.(*addrList).list {
		u, ok := getUser(owner)
		if !ok || !u.IsGuardian(guardian) {
			continue
		}
		for i := len(u.Incidents) - 1; i >= 0; i-- {
			inc, found := getIncident(u.Incidents[i])
			if !found {
				continue
			}
			if openOnly && !inc.Status.IsOpen() {
				continue
			}
			out = append(out, inc)
			if len(out) >= 50 {
				return out
			}
		}
	}
	// newest first across owners (small n: insertion sort)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].ID > out[j-1].ID; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func getEvidence(hash string) (*Evidence, bool) {
	h, ok := evidence.NormalizeHash(hash)
	if !ok {
		return nil, false
	}
	v := anchors.Get(h)
	if v == nil {
		return nil, false
	}
	return v.(*Evidence), true
}

func writeEvidence(b *jsonBuilder, ev *Evidence) {
	b.str("hash", ev.Hash)
	b.str("kind", ev.Kind)
	b.str("label", ev.Label)
	b.num("incident", int64(ev.Incident))
	b.str("owner", ev.Owner.String())
	b.str("submitter", ev.Submitter.String())
	b.num("height", ev.Height)
	b.num("time", ev.Time.Unix())
}

func writeIncident(b *jsonBuilder, inc *Incident, full bool) {
	b.num("id", int64(inc.ID))
	b.str("owner", inc.Owner.String())
	if u, ok := getUser(inc.Owner); ok {
		b.str("alias", u.Alias)
	}
	b.str("status", inc.Status.String())
	b.str("note", inc.Note)
	b.num("created", inc.Created.Unix())
	b.num("height", inc.CreatedHeight)
	if !inc.Resolved.IsZero() {
		b.num("resolved", inc.Resolved.Unix())
	}
	b.boolean("location_sealed", inc.LocationCommit != "")
	b.boolean("location_revealed", inc.LocationRevealed())
	if inc.LocationRevealed() {
		b.str("lat", inc.RevealedLat)
		b.str("lon", inc.RevealedLon)
	}
	b.num("evidence_count", int64(len(inc.Evidence)))
	b.num("responders", int64(len(inc.Responders)))
	if !full {
		return
	}
	b.str("location_commit", inc.LocationCommit)
	if inc.LocationRevealed() {
		b.str("salt", inc.RevealedSalt)
	}
	b.key("evidence")
	b.raw("[")
	for i, h := range inc.Evidence {
		if i > 0 {
			b.raw(",")
		}
		if ev, ok := getEvidence(h); ok {
			var eb jsonBuilder
			eb.open()
			writeEvidence(&eb, ev)
			eb.close()
			b.raw(eb.String())
		} else {
			b.raw("null")
		}
	}
	b.raw("]")
	b.key("timeline")
	b.raw("[")
	for i, e := range inc.Timeline {
		if i > 0 {
			b.raw(",")
		}
		var eb jsonBuilder
		eb.open()
		eb.num("height", e.Height)
		eb.num("time", e.Time.Unix())
		eb.str("actor", e.Actor.String())
		eb.str("kind", e.Kind)
		eb.str("text", e.Text)
		eb.close()
		b.raw(eb.String())
	}
	b.raw("]")
}

// ---------------------------------------------------------------------------
// Minimal JSON writer (objects of scalar fields, plus raw fragments).
// ---------------------------------------------------------------------------

type jsonBuilder struct {
	sb    strings.Builder
	first bool
}

func (b *jsonBuilder) open()  { b.sb.WriteString("{"); b.first = true }
func (b *jsonBuilder) close() { b.sb.WriteString("}") }
func (b *jsonBuilder) raw(s string) {
	b.sb.WriteString(s)
}

func (b *jsonBuilder) key(k string) {
	if !b.first {
		b.sb.WriteString(",")
	}
	b.first = false
	b.sb.WriteString(quote(k))
	b.sb.WriteString(":")
}

func (b *jsonBuilder) str(k, v string) { b.key(k); b.sb.WriteString(quote(v)) }
func (b *jsonBuilder) num(k string, v int64) {
	b.key(k)
	b.sb.WriteString(strconv.FormatInt(v, 10))
}

func (b *jsonBuilder) boolean(k string, v bool) {
	b.key(k)
	b.sb.WriteString(strconv.FormatBool(v))
}

func (b *jsonBuilder) String() string { return b.sb.String() }

const hexDigits = "0123456789abcdef"

// quote encodes s as a JSON string literal.
func quote(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			sb.WriteString("\\\"")
		case r == '\\':
			sb.WriteString("\\\\")
		case r == '\n':
			sb.WriteString("\\n")
		case r == '\r':
			sb.WriteString("\\r")
		case r == '\t':
			sb.WriteString("\\t")
		case r < 0x20 || r == 0x2028 || r == 0x2029:
			sb.WriteString("\\u")
			sb.WriteByte(hexDigits[(r>>12)&0xf])
			sb.WriteByte(hexDigits[(r>>8)&0xf])
			sb.WriteByte(hexDigits[(r>>4)&0xf])
			sb.WriteByte(hexDigits[r&0xf])
		default:
			sb.WriteRune(r)
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
