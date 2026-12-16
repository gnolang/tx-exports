package cachet

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// JSON getters for the web app (vm/qeval). They return plain strings and
// never expose internal pointers.

// StatsJSON returns the public counters.
func StatsJSON() string {
	return "{" +
		jint("drops", int64(stats.Drops)) + "," +
		jint("dropsClaimed", int64(stats.DropsClaimed)) + "," +
		jint("dropsRefunded", int64(stats.DropsRefunded)) + "," +
		jint("ugnotSent", stats.UgnotSent) + "," +
		jint("ugnotClaimed", stats.UgnotClaimed) + "," +
		jint("badges", int64(badges.Size())) + "," +
		jint("verifications", int64(stats.Verifications)) + "," +
		jint("keys", int64(keys.Size())) + "," +
		jint("domains", int64(byDomain.Size())) + "}"
}

// DropJSON returns one drop, or "null".
func DropJSON(id uint64) string {
	d := getDrop(id)
	if d == nil {
		return "null"
	}
	return dropJSON(d)
}

func dropJSON(d *Drop) string {
	return "{" +
		jint("id", int64(d.ID)) + "," +
		jstr("sender", d.Sender.String()) + "," +
		jstr("commitment", d.Commitment) + "," +
		jint("amount", d.Amount) + "," +
		jint("createdAt", d.CreatedAt) + "," +
		jint("expiresAt", d.ExpiresAt) + "," +
		jstr("memo", d.Memo) + "," +
		jstr("status", d.Status) + "," +
		jstr("claimedBy", d.ClaimedBy.String()) + "," +
		jint("claimedAt", d.ClaimedAt) + "," +
		jstr("domain", d.Domain) + "}"
}

// DropsBySenderJSON lists the drops a sender created, newest first (at most 50).
func DropsBySenderJSON(sender address) string {
	var out []string
	drops.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*Drop)
		if d.Sender == sender {
			out = append(out, dropJSON(d))
		}
		return len(out) >= 50
	})
	return "[" + strings.Join(out, ",") + "]"
}

// BadgeJSON returns addr's badge, or "null".
func BadgeJSON(addr address) string {
	b := getBadge(addr)
	if b == nil {
		return "null"
	}
	return "{" +
		jstr("addr", b.Addr.String()) + "," +
		jstr("domain", b.Domain) + "," +
		jstr("key", b.KeyRef) + "," +
		jstr("tier", b.Tier) + "," +
		jint("claimedAt", b.ClaimedAt) + "," +
		jint("emailTime", b.EmailTime) + "}"
}

// KeysJSON lists the key registry.
func KeysJSON() string {
	var out []string
	keys.Iterate("", "", func(_ string, v any) bool {
		k := v.(*KeyEntry)
		out = append(out, "{"+
			jstr("domain", k.Domain)+","+
			jstr("selector", k.Selector)+","+
			jstr("tier", k.Tier)+","+
			jstr("status", k.Status)+","+
			jstr("type", k.keyType)+","+
			jint("bits", int64(k.bits))+","+
			jint("uses", int64(k.Uses))+","+
			jint("proposedAt", k.ProposedAt)+","+
			jstr("proposer", k.Proposer.String())+","+
			jstr("txt", k.TXT)+"}")
		return false
	})
	return "[" + strings.Join(out, ",") + "]"
}

// DomainsJSON lists domains with their badge counts.
func DomainsJSON() string {
	var out []string
	byDomain.Iterate("", "", func(d string, v any) bool {
		out = append(out, "{"+jstr("domain", d)+","+jint("count", int64(v.(*avl.Tree).Size()))+"}")
		return false
	})
	return "[" + strings.Join(out, ",") + "]"
}

// FeedJSON returns the recent activity, newest first.
func FeedJSON() string {
	out := make([]string, 0, len(feed))
	for i := len(feed) - 1; i >= 0; i-- {
		a := feed[i]
		out = append(out, "{"+jstr("kind", a.Kind)+","+jstr("text", a.Text)+","+jint("time", a.Time)+"}")
	}
	return "[" + strings.Join(out, ",") + "]"
}

func jint(k string, v int64) string { return `"` + k + `":` + strconv.FormatInt(v, 10) }
func jstr(k, v string) string       { return `"` + k + `":` + jquote(v) }

func jquote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte("0123456789abcdef"[c>>4])
			b.WriteByte("0123456789abcdef"[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
