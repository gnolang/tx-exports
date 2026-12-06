package crier

import (
	"strconv"
	"strings"
)

// JSON getters for clients (the web app, the MCP server, delivery bridges).
// Read them with vm/qeval; they never change state.

// InboxJSON returns one inbox, newest notice first:
//
//	{"address":"g1...","unread":2,"received":5,"cleared":3,"channel":"",
//	 "muted":["gno.land/r/x/y"],"notices":[{"id":4,"height":1669804,
//	 "kind":"payment","from":"gno.land/r/x/y","fromCode":true,
//	 "title":"...","body":"...","link":"/r/x/y:c/1"}]}
func InboxJSON(addr address) string {
	var b strings.Builder
	b.WriteString(`{"address":` + jsonStr(addr.String()))
	ib := inboxOf(addr, false)
	if ib == nil {
		b.WriteString(`,"unread":0,"received":0,"cleared":0,"channel":"","muted":[],"notices":[]}`)
		return b.String()
	}
	b.WriteString(`,"unread":` + strconv.Itoa(len(ib.items)))
	b.WriteString(`,"received":` + strconv.Itoa(ib.received))
	b.WriteString(`,"cleared":` + strconv.Itoa(ib.cleared))
	b.WriteString(`,"channel":` + jsonStr(ib.channel))
	b.WriteString(`,"muted":[`)
	first := true
	ib.muted.Iterate("", "", func(k string, _ any) bool {
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(jsonStr(k))
		return false
	})
	b.WriteString(`],"notices":[`)
	for i := len(ib.items) - 1; i >= 0; i-- {
		if i != len(ib.items)-1 {
			b.WriteString(",")
		}
		writeNotice(&b, decode(addr, ib.items[i]))
	}
	b.WriteString("]}")
	return b.String()
}

// StatsJSON returns totals and every sender's counters:
//
//	{"sent":12,"live":5,"dismissed":7,"inboxes":3,
//	 "senders":[{"from":"gno.land/r/x/y","fromCode":true,"sent":7,"dismissed":6,"dropped":1}]}
func StatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"sent":` + strconv.Itoa(totalSent))
	b.WriteString(`,"live":` + strconv.Itoa(live))
	b.WriteString(`,"dismissed":` + strconv.Itoa(totalGone))
	b.WriteString(`,"inboxes":` + strconv.Itoa(inboxes.Size()))
	b.WriteString(`,"senders":[`)
	first := true
	senders.Iterate("", "", func(k string, v any) bool {
		st := v.(*senderStats)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(`{"from":` + jsonStr(k) + `,"fromCode":` + strconv.FormatBool(isRealm(k)))
		b.WriteString(`,"sent":` + strconv.Itoa(st.sent))
		b.WriteString(`,"dismissed":` + strconv.Itoa(st.dismissed))
		b.WriteString(`,"dropped":` + strconv.Itoa(st.dropped) + "}")
		return false
	})
	b.WriteString("]}")
	return b.String()
}

func writeNotice(b *strings.Builder, n *Notice) {
	b.WriteString(`{"id":` + strconv.FormatUint(n.ID, 10))
	b.WriteString(`,"height":` + strconv.FormatInt(n.Height, 10))
	b.WriteString(`,"kind":` + jsonStr(string(n.Kind)))
	b.WriteString(`,"from":` + jsonStr(n.From))
	b.WriteString(`,"fromCode":` + strconv.FormatBool(n.FromCode))
	b.WriteString(`,"title":` + jsonStr(n.Title))
	b.WriteString(`,"body":` + jsonStr(n.Body))
	b.WriteString(`,"link":` + jsonStr(n.Link) + "}")
}

const hexDigits = "0123456789abcdef"

// jsonStr quotes s as a JSON string.
func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c < 0x20 || c == '<' || c == '>' || c == '&':
			b.WriteString(`\u00`)
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
