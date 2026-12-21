// Package alerts gives any realm page a "Get alerts" button for Bellcote.
//
// Bellcote (bellcote.vercel.app) sends Telegram, Discord or webhook alerts
// when a realm emits an event. A watch is a realm path, an event name and,
// optionally, a field: with no value, it means "when that field is the
// reader's own address"; with a value, "when that field equals it".
//
//	import alerts "gno.land/p/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/alerts/v1"
//
//	alerts.Button("🔔 Get alerts", "gno.land/r/you/app", "Claimed", "to", "")
//
// The button opens Bellcote's signing page with the watch filled in; the
// reader checks it and approves it in their own wallet. Nothing here calls
// another realm or keeps state.
package alerts

import (
	"strings"

	ui "gno.land/p/nym-bobkit001/ui/v1"
)

// Site is where the signing page lives.
const Site = "https://bellcote.vercel.app/sign/"

// WatchURL returns the link that sets up a watch on event in pkg.
// attr and value may be empty. It returns "" when pkg or event is unusable.
func WatchURL(pkg, event, attr, value string) string {
	if !strings.HasPrefix(pkg, "gno.land/") || strings.ContainsAny(pkg, " \t\n?#&") || !isWord(event) {
		return ""
	}
	if attr != "" && !isWord(attr) {
		return ""
	}
	u := Site + "?action=watch&pkg=" + escape(pkg) + "&event=" + escape(event)
	if attr != "" {
		u += "&attr=" + escape(attr)
		if value != "" {
			u += "&value=" + escape(value)
		}
	}
	return u
}

// Button returns a Bob button that opens the watch link. An unusable watch
// returns just the label, so a page never shows a broken button.
func Button(label, pkg, event, attr, value string, variants ...ui.Variant) string {
	u := WatchURL(pkg, event, attr, value)
	if u == "" {
		return ui.Text(label)
	}
	return ui.Button(label, u, variants...)
}

// Link is the same as Button, drawn as a plain markdown link.
func Link(label, pkg, event, attr, value string) string {
	u := WatchURL(pkg, event, attr, value)
	if u == "" {
		return ui.Text(label)
	}
	return ui.Link(label, u)
}

func isWord(s string) bool {
	if s == "" || len(s) > 64 {
		return false
	}
	for _, c := range s {
		if !(c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return false
		}
	}
	return true
}

const hexDigits = "0123456789ABCDEF"

// escape percent-encodes everything but letters, digits and - _ . ~ /
func escape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("-_.~/", c) >= 0 {
			b.WriteByte(c)
		} else {
			b.WriteByte('%')
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&15])
		}
	}
	return b.String()
}
