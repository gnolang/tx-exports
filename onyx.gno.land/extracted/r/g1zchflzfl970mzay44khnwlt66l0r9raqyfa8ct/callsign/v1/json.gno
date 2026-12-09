package callsign

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/xid"
)

// JSON read API for apps. Query with vm/qeval, e.g.
//   gnokey query vm/qeval --data 'gno.land/r/.../callsign.AccountJSON("1519409240217198592")'

// StatsJSON returns {"linked":n,"tips":n,"volume":ugnot,"attestors":n,"threshold":n}.
func StatsJSON() string {
	var w jw
	w.obj()
	w.int("linked", int64(linkCount))
	w.int("tips", totalTips)
	w.int("volume", totalValue)
	w.int("attestors", int64(attestors.Size()))
	w.int("threshold", int64(threshold))
	w.end()
	return w.String()
}

// AccountJSON describes X account uid: link state, X account age, totals and
// tips waiting for it. Works whether or not the account is linked.
func AccountJSON(uid string) string {
	n, err := xid.ParseID(uid)
	if err != nil {
		return "null"
	}
	uid = strconv.FormatUint(n, 10)
	now := time.Now().Unix()
	count, total := Held(uid)
	var w jw
	w.obj()
	w.str("uid", uid)
	w.int("created_at", xid.CreatedAt(n))
	w.int("age_days", xid.AgeDays(n, now))
	w.int("held_count", int64(count))
	w.int("held_total", total)
	v, linked := get(byUID, uid)
	w.bool("linked", linked)
	if linked {
		id := v.(*Identity)
		w.str("handle", id.Handle)
		w.str("address", id.Addr.String())
		w.bool("blue", id.Blue)
		w.int("linked_at", id.LinkedAt)
		w.str("tweet", id.Tweet)
		w.int("received", id.Received)
		w.int("received_count", int64(id.ReceivedCount))
		w.int("sent", id.Sent)
		w.int("sent_count", int64(id.SentCount))
	}
	if to, ready := PendingMove(uid); to != "" {
		w.str("moving_to", to.String())
		w.int("move_ready_at", ready)
	}
	w.end()
	return w.String()
}

// HandleJSON is AccountJSON for a linked handle, or {"linked":false}.
func HandleJSON(handle string) string {
	h, err := xid.NormalizeHandle(handle)
	if err != nil {
		return "null"
	}
	v, ok := get(byHandle, h)
	if !ok {
		return `{"linked":false,"handle":"` + h + `"}`
	}
	return AccountJSON(v.(string))
}

// AddressJSON is AccountJSON for an address, or {"linked":false}.
func AddressJSON(addr address) string {
	uid := UIDOf(addr)
	if uid == "" {
		return `{"linked":false}`
	}
	return AccountJSON(uid)
}

// TipsJSON returns up to limit tips, newest first, skipping offset.
func TipsJSON(offset, limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	var w jw
	w.arr()
	tips.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		writeTip(&w, v.(Tip))
		return false
	})
	w.endArr()
	return w.String()
}

// HeldJSON lists the tips waiting for X account uid.
func HeldJSON(uid string) string {
	var w jw
	w.arr()
	prefix := uid + "/"
	held.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		writeTip(&w, mustTip(tipIDFromHeldKey(k)))
		return false
	})
	w.endArr()
	return w.String()
}

// TipJSON returns one tip or null.
func TipJSON(id uint64) string {
	v, ok := get(tips, tipKey(id))
	if !ok {
		return "null"
	}
	var w jw
	writeTip(&w, v.(Tip))
	return w.String()
}

// LinksJSON returns the most recently linked accounts, newest first.
func LinksJSON() string {
	var w jw
	w.arr()
	for i := len(recent) - 1; i >= 0; i-- {
		v, ok := get(byUID, recent[i])
		if !ok {
			continue
		}
		id := v.(*Identity)
		w.obj()
		w.str("uid", id.UID)
		w.str("handle", id.Handle)
		w.str("address", id.Addr.String())
		w.int("linked_at", id.LinkedAt)
		w.end()
	}
	w.endArr()
	return w.String()
}

func writeTip(w *jw, t Tip) {
	w.obj()
	w.int("id", int64(t.ID))
	w.str("from", t.From.String())
	if n := NameOf(t.From); n != "" {
		w.str("from_name", n)
	}
	w.str("uid", t.UID)
	w.str("handle", t.Handle)
	w.int("amount", t.Amount)
	w.str("memo", t.Memo)
	w.str("status", t.Status.String())
	w.int("created_at", t.CreatedAt)
	w.int("expires_at", t.ExpiresAt)
	if t.Status != TipHeld {
		w.str("paid_to", t.PaidTo.String())
		w.int("settled_at", t.SettledAt)
	}
	w.end()
}

// jw is a tiny JSON writer: just enough for flat objects and arrays of them.
type jw struct {
	b     strings.Builder
	first []bool
}

func (w *jw) sep() {
	if len(w.first) == 0 {
		return
	}
	i := len(w.first) - 1
	if !w.first[i] {
		w.b.WriteByte(',')
	}
	w.first[i] = false
}

func (w *jw) obj()    { w.sep(); w.b.WriteByte('{'); w.first = append(w.first, true) }
func (w *jw) arr()    { w.sep(); w.b.WriteByte('['); w.first = append(w.first, true) }
func (w *jw) end()    { w.b.WriteByte('}'); w.first = w.first[:len(w.first)-1] }
func (w *jw) endArr() { w.b.WriteByte(']'); w.first = w.first[:len(w.first)-1] }

func (w *jw) key(k string) { w.sep(); w.b.WriteString(quote(k)); w.b.WriteByte(':') }

func (w *jw) str(k, v string) { w.key(k); w.b.WriteString(quote(v)) }
func (w *jw) int(k string, v int64) {
	w.key(k)
	w.b.WriteString(strconv.FormatInt(v, 10))
}

func (w *jw) bool(k string, v bool) {
	w.key(k)
	if v {
		w.b.WriteString("true")
	} else {
		w.b.WriteString("false")
	}
}

func (w *jw) String() string { return w.b.String() }

const hexdigits = "0123456789abcdef"

func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c < 0x20 || c == '<' || c == '>' || c == '&':
			b.WriteString(`\u00`)
			b.WriteByte(hexdigits[c>>4])
			b.WriteByte(hexdigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
