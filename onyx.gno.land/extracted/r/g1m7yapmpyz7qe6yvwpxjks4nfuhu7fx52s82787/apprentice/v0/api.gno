package apprentice

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// JSON read API, for the Apprentice web app and anyone else. Query it for
// free with vm/qeval, e.g. StatsJSON() or LearnerJSON("g1...").

// StatsJSON returns the course totals.
func StatsJSON() string {
	return ufmt.Sprintf(`{"learners":%d,"masters":%d,"graded":%d,"height":%d}`,
		len(order), len(graduates), graded, runtime.ChainHeight())
}

// LearnerJSON returns one learner's transcript.
func LearnerJSON(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return `{"error":"not an address"}`
	}
	l := getLearner(addr)
	if l == nil {
		return ufmt.Sprintf(`{"addr":%s,"enrolled":false,"ticket":%d}`, jsonStr(addrStr), Ticket(addr))
	}
	return ufmt.Sprintf(`{"addr":%s,"enrolled":true,"nick":%s,"rank":%s,"passed":[%d,%d,%d,%d],"stall":%s,"measure":%s,"feedback":%s,"attempts":%d,"ticket":%d,"joined":%d}`,
		jsonStr(addrStr), jsonStr(l.Nick), jsonStr(l.rank()),
		l.Passed[0], l.Passed[1], l.Passed[2], l.Passed[3],
		jsonStr(l.Stall), jsonStr(l.Measure), jsonStr(l.Feedback), l.Attempts, Ticket(addr), l.Joined)
}

// ClassJSON returns the latest 100 learners, newest first.
func ClassJSON() string {
	var b strings.Builder
	b.WriteString("[")
	stop := 0
	if len(order) > 100 {
		stop = len(order) - 100
	}
	for i := len(order) - 1; i >= stop; i-- {
		l := getLearner(address(order[i]))
		if i != len(order)-1 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"n":%d,"addr":%s,"nick":%s,"rank":%s,"done":%d}`,
			i+1, jsonStr(order[i]), jsonStr(l.Nick), jsonStr(l.rank()), l.passedCount()))
	}
	b.WriteString("]")
	return b.String()
}

// FeedJSON returns the latest graded hand-ins, newest first.
func FeedJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i := len(feed) - 1; i >= 0; i-- {
		e := feed[i]
		if i != len(feed)-1 {
			b.WriteString(",")
		}
		nick := ""
		if l := getLearner(address(e.Learner)); l != nil {
			nick = l.Nick
		}
		b.WriteString(ufmt.Sprintf(`{"height":%d,"addr":%s,"nick":%s,"lesson":%d,"passed":%t,"realm":%s}`,
			e.Height, jsonStr(e.Learner), jsonStr(nick), e.Lesson, e.Passed, jsonStr(e.Realm)))
	}
	b.WriteString("]")
	return b.String()
}

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			b.WriteString(`\"`)
		case r == '\\':
			b.WriteString(`\\`)
		case r == '\n':
			b.WriteString(`\n`)
		case r < 0x20:
			const hex = "0123456789abcdef"
			b.WriteString(`\u00`)
			b.WriteByte(hex[r>>4])
			b.WriteByte(hex[r&15])
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
