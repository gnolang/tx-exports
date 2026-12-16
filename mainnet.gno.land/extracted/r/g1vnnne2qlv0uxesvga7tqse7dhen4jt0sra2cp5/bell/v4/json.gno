package bell

import (
	"strconv"
	"strings"
)

// JSON getters, for apps and dashboards that read Bellcote with vm/qeval
// instead of parsing its Markdown pages.

// InboxJSON returns user's notices, newest first, as a JSON array.
func InboxJSON(user address) string {
	acc := findAccount(user)
	var b strings.Builder
	b.WriteString("[")
	if acc != nil {
		first := true
		acc.newestFirst(func(n notice) {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(`{"id":` + strconv.FormatUint(n.id, 10) +
				`,"from":` + jsonString(n.from) +
				`,"kind":` + jsonString(n.kind) +
				`,"title":` + jsonString(n.title) +
				`,"link":` + jsonString(n.link) +
				`,"height":` + strconv.FormatInt(n.height, 10) +
				`,"read":` + strconv.FormatBool(n.read) + `}`)
		})
	}
	b.WriteString("]")
	return b.String()
}

// AccountJSON returns what a user has set up: unread count, allowed realms,
// watches and whether a chat link was requested.
func AccountJSON(user address) string {
	acc := findAccount(user)
	var b strings.Builder
	b.WriteString(`{"unread":` + strconv.Itoa(UnreadCount(user)) + `,"linked":` + strconv.FormatBool(IsLinked(user)) + `,"allowed":[`)
	if acc != nil {
		for i, a := range acc.allowed {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(jsonString(a.sender))
		}
	}
	b.WriteString(`],"watches":[`)
	if acc != nil {
		for i, w := range acc.watches {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"id":` + strconv.FormatUint(w.ID, 10) + `,"pkg_path":` + jsonString(w.PkgPath) +
				`,"event_type":` + jsonString(w.EventType) + `,"attr_key":` + jsonString(w.AttrKey) + `}`)
		}
	}
	b.WriteString("]}")
	return b.String()
}

// StatsJSON returns the realm's totals.
func StatsJSON() string {
	return `{"posted":` + strconv.FormatUint(totalPosted, 10) +
		`,"read":` + strconv.FormatUint(totalRead, 10) +
		`,"dismissed":` + strconv.FormatUint(totalDismissed, 10) +
		`,"watches":` + strconv.Itoa(activeWatches) +
		`,"sending_realms":` + strconv.Itoa(senders.Size()) +
		`,"users":` + strconv.Itoa(accounts.Size()) + `}`
}

// SenderJSON returns one sending realm's numbers, including why notices
// were refused. Unknown realms get zeros.
func SenderJSON(pkgPath string) string {
	s := &senderStats{}
	if v := senders.Get(pkgPath); v != nil {
		s = v.(*senderStats)
	}
	return `{"realm":` + jsonString(pkgPath) +
		`,"sent":` + strconv.FormatUint(s.sent, 10) +
		`,"read":` + strconv.FormatUint(s.delivered, 10) +
		`,"allowed_by":` + strconv.Itoa(allowedBy(pkgPath)) +
		`,"refused":{"not_allowed":` + strconv.FormatUint(s.notAllowed, 10) +
		`,"rate_limited":` + strconv.FormatUint(s.limited, 10) +
		`,"inbox_full":` + strconv.FormatUint(s.full, 10) +
		`,"too_many_unread":` + strconv.FormatUint(s.tooMany, 10) + `}}`
}

// jsonString quotes s as a JSON string.
func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, c := range s {
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c < 0x20 || c == 0x7f || c == '<' || c == '>' || c == '&':
			b.WriteString(`\u00`)
			b.WriteByte("0123456789abcdef"[c>>4])
			b.WriteByte("0123456789abcdef"[c&0xf])
		default:
			b.WriteRune(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
