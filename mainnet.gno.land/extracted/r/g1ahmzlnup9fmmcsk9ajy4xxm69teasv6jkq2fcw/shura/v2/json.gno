package shura

import (
	"strconv"
	"strings"
)

// A JSON read API for web apps and indexers, served through Render so any
// client can read it with one vm/qrender query:
//
//	api/overview        rooms, cases waiting for a vote, recent decisions
//	api/room/<name>     a room: rules, members, stats, cases, history
//	api/case/<id>       a case with ballots and timeline
//	api/queue/<g1addr>  cases an address can vote on, and its own content under review

func renderAPI(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "overview":
		return apiOverview()
	case len(parts) == 2 && parts[0] == "room":
		v := rooms.Get(parts[1])
		if v == nil {
			return jerr("no such room")
		}
		return roomJSON(v.(*Room), true)
	case len(parts) == 2 && parts[0] == "case":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return jerr("bad case id")
		}
		v := cases.Get(padID(id))
		if v == nil {
			return jerr("no such case")
		}
		return caseJSON(v.(*Case), true)
	case len(parts) == 2 && parts[0] == "queue":
		return apiQueue(address(parts[1]))
	}
	return jerr("unknown endpoint")
}

func apiOverview() string {
	var b jw
	b.open('{')
	b.key("realm").str(pkgPath)
	b.key("height").num(height())
	b.key("rooms").open('[')
	for i := len(roomOrder) - 1; i >= 0; i-- {
		b.raw(roomJSON(mustRoom(roomOrder[i]), false))
	}
	b.close(']')
	b.key("waiting").open('[')
	for _, c := range collect(allOrder, func(c *Case) bool { return c.Status == StatusOpen || c.Status == StatusAppealed }, 30) {
		b.raw(caseJSON(c, false))
	}
	b.close(']')
	b.key("recent").open('[')
	for _, c := range collect(allOrder, func(c *Case) bool { return c.Status != StatusOpen && c.Status != StatusAppealed }, 30) {
		b.raw(caseJSON(c, false))
	}
	b.close(']')
	b.close('}')
	return b.String()
}

func apiQueue(a address) string {
	if !a.IsValid() {
		return jerr("bad address")
	}
	var b jw
	b.open('{')
	b.key("address").str(a.String())
	b.key("canVote").open('[')
	n := 0
	for i := len(allOrder) - 1; i >= 0 && n < 50; i-- {
		c := mustCase(allOrder[i])
		if mustRoom(c.Room).canJudge(c, a) {
			b.raw(caseJSON(c, false))
			n++
		}
	}
	b.close(']')
	b.key("aboutMe").open('[')
	n = 0
	for i := len(allOrder) - 1; i >= 0 && n < 50; i-- {
		c := mustCase(allOrder[i])
		if c.Author == a {
			b.raw(caseJSON(c, false))
			n++
		}
	}
	b.close(']')
	b.key("rooms").open('[')
	for _, name := range roomOrder {
		if mustRoom(name).isMember(a) {
			b.str(name)
		}
	}
	b.close(']')
	b.key("pendingIn").open('[')
	for _, name := range roomOrder {
		if r := mustRoom(name); r.isMember(a) && !r.canVote(a) {
			b.str(name)
		}
	}
	b.close(']')
	b.key("canVouch").open('[')
	n = 0
	for _, name := range roomOrder {
		r := mustRoom(name)
		if !r.canVote(a) {
			continue
		}
		r.members.Iterate("", "", func(_ string, v any) bool {
			m := v.(*Member)
			if m.Pending && m.Addr != a && !hasAddr(m.Vouchers, a) && n < 20 {
				b.open('{')
				b.key("room").str(name)
				b.key("address").str(m.Addr.String())
				b.key("vouchers").num(int64(len(m.Vouchers)))
				b.key("needed").num(int64(r.Vouches))
				b.close('}')
				n++
			}
			return false
		})
	}
	b.close(']')
	b.close('}')
	return b.String()
}

func roomJSON(r *Room, full bool) string {
	var b jw
	b.open('{')
	b.key("name").str(r.Name)
	b.key("about").str(r.About)
	b.key("owner").str(r.Owner.String())
	b.key("mode").str(r.Mode.String())
	b.key("quorum").num(int64(r.Quorum))
	b.key("created").num(r.Created)
	b.key("members").num(int64(r.members.Size()))
	b.key("vouches").num(int64(r.Vouches))
	b.key("rules").open('[')
	for _, rule := range r.Rules {
		b.str(rule)
	}
	b.close(']')
	st := r.stats()
	b.key("stats").open('{')
	b.key("cases").num(int64(st.cases))
	b.key("open").num(int64(st.open))
	b.key("hidden").num(int64(st.hidden))
	b.key("kept").num(int64(st.kept))
	b.key("appeals").num(int64(st.appeals))
	b.key("restored").num(int64(st.restored))
	b.key("upheld").num(int64(st.upheld))
	b.key("avgBlocksToDecide").num(st.avgBlocks)
	b.close('}')
	if full {
		b.key("memberList").open('[')
		r.members.Iterate("", "", func(_ string, v any) bool {
			m := v.(*Member)
			b.open('{')
			b.key("address").str(m.Addr.String())
			b.key("since").num(m.Since)
			b.key("votes").num(int64(m.Votes))
			b.key("hides").num(int64(m.Hides))
			b.key("overturned").num(int64(m.Overturned))
			b.key("upheld").num(int64(m.Upheld))
			b.key("pending").boolean(m.Pending)
			b.key("gave").num(int64(m.Gave))
			b.key("vouchers").open('[')
			for _, v := range m.Vouchers {
				b.str(v.String())
			}
			b.close(']')
			b.close('}')
			return false
		})
		b.close(']')
		b.key("cases").open('[')
		for i := len(r.cases) - 1; i >= 0; i-- {
			b.raw(caseJSON(mustCase(r.cases[i]), false))
		}
		b.close(']')
		b.key("history").open('[')
		for i := len(r.history) - 1; i >= 0; i-- {
			entryJSON(&b, r.history[i])
		}
		b.close(']')
	}
	b.close('}')
	return b.String()
}

func caseJSON(c *Case, full bool) string {
	r := mustRoom(c.Room)
	var b jw
	b.open('{')
	b.key("id").num(int64(c.ID))
	b.key("room").str(c.Room)
	b.key("status").str(c.Status.String())
	b.key("app").str(c.App)
	b.key("item").str(c.Item)
	b.key("link").str(c.Link)
	b.key("excerpt").str(c.Excerpt)
	b.key("author").str(c.Author.String())
	b.key("reporter").str(c.Reporters[0].String())
	b.key("reporters").num(int64(len(c.Reporters)))
	b.key("rule").num(int64(c.Rule))
	b.key("ruleText").str(r.ruleText(c.Rule))
	b.key("reason").str(c.Reason)
	b.key("opened").num(c.Opened)
	b.key("decided").num(c.Decided)
	b.key("board").boolean(c.Board)
	b.key("needed").num(int64(r.needed(c, c.Status == StatusAppealed)))
	b.key("hide").num(int64(count(c.First, "hide")))
	b.key("keep").num(int64(count(c.First, "keep")))
	b.key("restore").num(int64(count(c.Second, "restore")))
	b.key("uphold").num(int64(count(c.Second, "uphold")))
	if c.AppealBy != "" {
		b.key("appealBy").str(c.AppealBy.String())
		b.key("appealWhy").str(c.AppealWhy)
	}
	if full {
		if c.Status == StatusAppealed && r.Mode != Solo {
			b.key("eligibleForAppeal").num(int64(r.eligibleForAppeal(c)))
		}
		b.key("first").open('[')
		for _, v := range c.First {
			ballotJSON(&b, v)
		}
		b.close(']')
		b.key("second").open('[')
		for _, v := range c.Second {
			ballotJSON(&b, v)
		}
		b.close(']')
		prec, ph, ps := r.precedent(c, 5)
		b.key("precedent").open('{')
		b.key("hidden").num(int64(ph))
		b.key("shown").num(int64(ps))
		b.key("cases").open('[')
		for _, o := range prec {
			b.raw(caseJSON(o, false))
		}
		b.close(']')
		b.close('}')
		b.key("timeline").open('[')
		for _, e := range c.Timeline {
			entryJSON(&b, e)
		}
		b.close(']')
	}
	b.close('}')
	return b.String()
}

func ballotJSON(b *jw, v Ballot) {
	b.open('{')
	b.key("who").str(v.Who.String())
	b.key("choice").str(v.Choice)
	b.key("note").str(v.Note)
	b.key("at").num(v.At)
	b.close('}')
}

func entryJSON(b *jw, e Entry) {
	b.open('{')
	b.key("at").num(e.At)
	b.key("who").str(e.Who.String())
	b.key("what").str(e.What)
	b.close('}')
}

func jerr(msg string) string {
	var b jw
	b.open('{')
	b.key("error").str(msg)
	b.close('}')
	return b.String()
}

// --- room statistics: the live transparency report ---

type roomStats struct {
	cases, open, hidden, kept, appeals, restored, upheld int
	avgBlocks                                            int64
}

func (r *Room) stats() roomStats {
	var s roomStats
	var total, decided int64
	for _, id := range r.cases {
		c := mustCase(id)
		s.cases++
		switch c.Status {
		case StatusOpen:
			s.open++
		case StatusKept:
			s.kept++
		case StatusHidden:
			s.hidden++
		case StatusAppealed:
			s.hidden++
			s.appeals++
		case StatusRestored:
			s.appeals++
			s.restored++
		case StatusUpheld:
			s.hidden++
			s.appeals++
			s.upheld++
		}
		if c.Status != StatusOpen {
			firstDecision := c.Decided
			for _, e := range c.Timeline {
				if e.Who == "" && strings.HasPrefix(e.What, "Decided") {
					firstDecision = e.At
					break
				}
			}
			total += firstDecision - c.Opened
			decided++
		}
	}
	if decided > 0 {
		s.avgBlocks = total / decided
	}
	return s
}

// --- a tiny JSON writer ---

type jw struct {
	sb    strings.Builder
	comma []bool // per open container: does the next value need a comma
}

func (b *jw) sep() {
	n := len(b.comma)
	if n == 0 {
		return
	}
	if b.comma[n-1] {
		b.sb.WriteByte(',')
	}
	b.comma[n-1] = true
}

func (b *jw) open(c byte) *jw {
	b.sep()
	b.sb.WriteByte(c)
	b.comma = append(b.comma, false)
	return b
}

func (b *jw) close(c byte) *jw {
	b.sb.WriteByte(c)
	b.comma = b.comma[:len(b.comma)-1]
	return b
}

// key writes "k": and leaves the next value to skip its comma.
func (b *jw) key(k string) *jw {
	b.sep()
	b.sb.WriteString(quote(k))
	b.sb.WriteByte(':')
	b.comma[len(b.comma)-1] = false
	return b
}

func (b *jw) str(s string) *jw     { b.sep(); b.sb.WriteString(quote(s)); return b }
func (b *jw) num(n int64) *jw      { b.sep(); b.sb.WriteString(strconv.FormatInt(n, 10)); return b }
func (b *jw) raw(s string) *jw     { b.sep(); b.sb.WriteString(s); return b }
func (b *jw) boolean(v bool) *jw {
	b.sep()
	if v {
		b.sb.WriteString("true")
	} else {
		b.sb.WriteString("false")
	}
	return b
}
func (b *jw) String() string { return b.sb.String() }

func quote(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for _, c := range s {
		switch c {
		case '"':
			sb.WriteString("\\\"")
		case '\\':
			sb.WriteString("\\\\")
		case '\n':
			sb.WriteString("\\n")
		case '\r':
			sb.WriteString("\\r")
		case '\t':
			sb.WriteString("\\t")
		default:
			if c < 0x20 {
				h := strconv.FormatInt(int64(c), 16)
				for len(h) < 4 {
					h = "0" + h
				}
				sb.WriteString("\\u" + h)
			} else {
				sb.WriteRune(c)
			}
		}
	}
	sb.WriteByte('"')
	return sb.String()
}

func hasAddr(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}
