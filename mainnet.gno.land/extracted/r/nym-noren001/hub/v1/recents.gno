package hub

import (
	"strings"
)

// A page's recent supporters are packed into one string, newest first, one
// line per payment:
//
//	fan|ugnot|height|kind|message
//
// Keeping them in a single string means a payment changes the storage deposit
// only by the length of its line, and by nothing once the list is full and the
// oldest line drops off. A slice of structs would store a new object for every
// payment. The message comes last and may contain "|"; it never contains a
// line break, since every message passes noren.CheckLine.
func pushRecent(p *page, r recent) {
	line := r.fan.String() + "|" + i64(r.ugnot) + "|" + i64(r.at) + "|" + r.kind + "|" + r.msg
	lines := []string{line}
	if p.recentLog != "" {
		lines = append(lines, strings.Split(p.recentLog, "\n")...)
	}
	if len(lines) > RecentSize {
		lines = lines[:RecentSize]
	}
	p.recentLog = strings.Join(lines, "\n")
}

// recentsOf unpacks a page's recent supporters, newest first.
func recentsOf(p *page) []recent {
	out := []recent{}
	if p.recentLog == "" {
		return out
	}
	for _, line := range strings.Split(p.recentLog, "\n") {
		f := strings.SplitN(line, "|", 5)
		if len(f) != 5 {
			panic("noren hub: corrupt recent supporter")
		}
		out = append(out, recent{fan: address(f[0]), ugnot: atoi64(f[1]), at: atoi64(f[2]), kind: f[3], msg: f[4]})
	}
	return out
}
