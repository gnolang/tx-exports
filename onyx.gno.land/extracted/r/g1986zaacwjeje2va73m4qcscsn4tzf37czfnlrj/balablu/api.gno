package balablu

// JSON views for the BalaBlu web app, served through Render("api/…") so a
// browser can read them with one RPC query (vm/qrender). There is no
// encoding/json in Gno yet, so we build the JSON by hand.

import (
	"strconv"
	"strings"
)

type jw struct{ b strings.Builder }

func (w *jw) raw(s string) *jw { w.b.WriteString(s); return w }

func (w *jw) str(s string) *jw {
	w.b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"':
			w.b.WriteString(`\"`)
		case r == '\\':
			w.b.WriteString(`\\`)
		case r == '\n':
			w.b.WriteString(`\n`)
		case r == '\r':
			w.b.WriteString(`\r`)
		case r == '\t':
			w.b.WriteString(`\t`)
		case r < 0x20:
			h := "0123456789abcdef"
			w.b.WriteString(`\u00`)
			w.b.WriteByte(h[r>>4])
			w.b.WriteByte(h[r&15])
		default:
			w.b.WriteRune(r)
		}
	}
	w.b.WriteByte('"')
	return w
}

func (w *jw) key(k string) *jw { return w.str(k).raw(":") }
func (w *jw) num(n int64) *jw  { return w.raw(strconv.FormatInt(n, 10)) }
func (w *jw) bool(v bool) *jw {
	if v {
		return w.raw("true")
	}
	return w.raw("false")
}

func statusName(s int) string {
	switch s {
	case StatusFact:
		return "fact"
	case StatusBalablu:
		return "balablu"
	}
	return "open"
}

func (w *jw) claimSummary(c *Claim) {
	f, b := c.tally()
	w.raw("{").key("id").num(int64(c.ID)).
		raw(",").key("text").str(c.Text).
		raw(",").key("page").str(c.PageSlug).
		raw(",").key("status").str(statusName(c.Status)).
		raw(",").key("odds_bp").num(c.YesBP()).
		raw(",").key("volume").num(c.Volume).
		raw(",").key("traders").num(int64(len(c.Traders))).
		raw(",").key("sources").num(int64(len(c.Sources))).
		raw(",").key("votes_fact").num(int64(f)).
		raw(",").key("votes_balablu").num(int64(b)).
		raw(",").key("created").num(c.Created).
		raw(",").key("resolved").num(c.Resolved).
		raw("}")
}

func apiState() string {
	w := &jw{}
	w.raw("{").key("height").num(height()).
		raw(",").key("players").num(int64(len(players))).
		raw(",").key("council_need").num(int64(councilNeed())).
		raw(",").key("relayer").str(string(relayer)).
		raw(",").key("council").raw("[")
	for i, a := range councilList {
		if i > 0 {
			w.raw(",")
		}
		w.str(string(a))
	}
	w.raw("],").key("pages").raw("[")
	for i, s := range pageOrder {
		p := pages[s]
		if i > 0 {
			w.raw(",")
		}
		w.raw("{").key("slug").str(p.Slug).raw(",").key("title").str(p.Title).raw(",").key("version").num(int64(p.Version)).raw("}")
	}
	w.raw("],").key("claims").raw("[")
	for i, c := range claims {
		if i > 0 {
			w.raw(",")
		}
		w.claimSummary(c)
	}
	w.raw("]}")
	return w.b.String()
}

func apiClaim(id int) string {
	c := getClaim(id)
	if c == nil {
		return `{"error":"no such claim"}`
	}
	w := &jw{}
	w.raw("{").key("claim")
	w.claimSummary(c)
	w.raw(",").key("rule").str(c.Rule).
		raw(",").key("author").str(string(c.Author)).
		raw(",").key("pool_yes").num(c.Yes).
		raw(",").key("pool_no").num(c.No).
		raw(",").key("source_list").raw("[")
	for i, s := range c.Sources {
		if i > 0 {
			w.raw(",")
		}
		w.raw("{").key("url").str(s.URL).raw(",").key("quote").str(s.Quote).raw(",").key("by").str(string(s.By)).raw("}")
	}
	w.raw("],").key("votes").raw("[")
	i := 0
	for _, a := range councilList {
		v, ok := c.Votes[a]
		if !ok {
			continue
		}
		if i > 0 {
			w.raw(",")
		}
		i++
		w.raw("{").key("member").str(string(a)).raw(",").key("vote").str(statusName(v)).raw("}")
	}
	w.raw("],").key("holders").raw("[")
	for j, a := range c.Traders {
		p := c.Pos[a]
		if j > 0 {
			w.raw(",")
		}
		w.raw("{").key("who").str(string(a)).raw(",").key("yes").num(p.Yes).raw(",").key("no").num(p.No).raw("}")
	}
	w.raw("]}")
	return w.b.String()
}

func apiPage(slug string) string {
	p := pages[slug]
	if p == nil {
		return `{"error":"no such page"}`
	}
	w := &jw{}
	w.raw("{").key("slug").str(p.Slug).
		raw(",").key("title").str(p.Title).
		raw(",").key("body").str(p.Body).
		raw(",").key("version").num(int64(p.Version)).
		raw(",").key("updated").num(p.Updated).
		raw(",").key("author").str(string(p.Author)).
		raw("}")
	return w.b.String()
}

func apiPlayer(who address) string {
	w := &jw{}
	w.raw("{").key("who").str(string(who)).
		raw(",").key("joined").bool(joined[who]).
		raw(",").key("points").num(balances[who]).
		raw(",").key("net_worth").num(netWorth(who)).
		raw(",").key("council").bool(council[who]).
		raw(",").key("positions").raw("[")
	i := 0
	for _, c := range claims {
		p := c.Pos[who]
		if p == nil {
			continue
		}
		if i > 0 {
			w.raw(",")
		}
		i++
		w.raw("{").key("id").num(int64(c.ID)).
			raw(",").key("yes").num(p.Yes).
			raw(",").key("no").num(p.No).
			raw(",").key("collected").bool(p.Collected).
			raw(",").key("value").num(c.valueOf(p)).
			raw(",").key("status").str(statusName(c.Status)).
			raw("}")
	}
	w.raw("]}")
	return w.b.String()
}

type lbRow struct {
	who address
	nw  int64
}

// leaderboard: real wallets only (guests are shown separately in the app).
func topPlayers(n int, guests bool) []lbRow {
	rows := []lbRow{}
	for _, a := range players {
		if isGuest(a) != guests {
			continue
		}
		rows = append(rows, lbRow{a, netWorth(a)})
	}
	// insertion sort, highest first
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].nw > rows[j-1].nw; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > n {
		rows = rows[:n]
	}
	return rows
}

func apiLeaderboard() string {
	w := &jw{}
	w.raw("{")
	for k, guests := range []bool{false, true} {
		if k > 0 {
			w.raw(",")
		}
		if guests {
			w.key("guests")
		} else {
			w.key("wallets")
		}
		w.raw("[")
		for i, r := range topPlayers(20, guests) {
			if i > 0 {
				w.raw(",")
			}
			w.raw("{").key("who").str(string(r.who)).raw(",").key("net_worth").num(r.nw).raw("}")
		}
		w.raw("]")
	}
	w.raw("}")
	return w.b.String()
}

func renderAPI(path string) string {
	switch {
	case path == "state":
		return apiState()
	case path == "leaderboard":
		return apiLeaderboard()
	case strings.HasPrefix(path, "claim/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "claim/"))
		if err != nil {
			return `{"error":"bad claim id"}`
		}
		return apiClaim(id)
	case strings.HasPrefix(path, "page/"):
		return apiPage(strings.TrimPrefix(path, "page/"))
	case strings.HasPrefix(path, "player/"):
		return apiPlayer(address(strings.TrimPrefix(path, "player/")))
	}
	return `{"error":"unknown api path"}`
}
