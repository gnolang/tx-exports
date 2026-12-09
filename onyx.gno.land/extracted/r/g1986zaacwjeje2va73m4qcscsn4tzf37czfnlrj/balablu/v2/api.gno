package balablu

// JSON views for the BalaBlu web app and other apps, served through
// Render("api/…") so a browser can read them with one RPC query
// (vm/qrender). There is no encoding/json in Gno yet, so the JSON is built
// by hand.

import (
	"strconv"
	"strings"
	"time"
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
	case StatusChallenged:
		return "challenged"
	case StatusEscalated:
		return "escalated"
	case StatusFact:
		return "fact"
	case StatusBalablu:
		return "balablu"
	case StatusVoid:
		return "void"
	}
	return "open"
}

func (w *jw) claimSummary(c *Claim) {
	f, b := c.tally()
	w.raw("{").key("id").num(int64(c.ID)).
		raw(",").key("text").str(c.Text).
		raw(",").key("kind").str(c.Kind).
		raw(",").key("page").str(c.PageSlug).
		raw(",").key("status").str(statusName(c.Status)).
		raw(",").key("odds_bp").num(c.YesBP()).
		raw(",").key("volume").num(c.Volume).
		raw(",").key("traders").num(int64(len(c.Traders))).
		raw(",").key("sources").num(int64(len(c.Sources))).
		raw(",").key("created").num(c.Created).
		raw(",").key("settles").num(c.Settles).
		raw(",").key("settle_by").str(c.SettleBy).
		raw(",").key("resolved").num(c.Resolved).
		raw(",").key("corrects").num(int64(c.Corrects)).
		raw(",").key("corrected_by").num(int64(c.CorrectedBy)).
		raw(",").key("votes_fact").num(int64(f)).
		raw(",").key("votes_balablu").num(int64(b))
	if r := c.Ruling; r != nil {
		next := lastBond(r) * 2
		if next < BaseBond {
			next = BaseBond
		}
		w.raw(",").key("ruling").raw("{").
			key("proposed").str(statusName(r.Proposed)).
			raw(",").key("objections").num(int64(r.Objections)).
			raw(",").key("started").num(r.Started).
			raw(",").key("deadline").num(r.Deadline).
			raw(",").key("by_council").bool(r.ByCouncil).
			raw(",").key("next_bond").num(next).
			raw("}")
	}
	w.raw("}")
}

func (w *jw) pageSummary(p *Page) {
	bp, settled, total := ProjectScore(p.Slug)
	w.raw("{").key("slug").str(p.Slug).
		raw(",").key("title").str(p.Title).
		raw(",").key("kind").str(p.Kind).
		raw(",").key("category").str(p.Category).
		raw(",").key("version").num(int64(p.Version)).
		raw(",").key("updated").num(p.Updated)
	if total > 0 {
		w.raw(",").key("checklist").raw("{").key("score_bp").num(bp).raw(",").key("settled").num(int64(settled)).raw(",").key("total").num(int64(total)).raw("}")
	}
	w.raw("}")
}

func apiState() string {
	t := time.Now().Unix()
	w := &jw{}
	w.raw("{").key("now").num(t).
		raw(",").key("season").str(seasonOf(t)).
		raw(",").key("players").num(int64(len(players))).
		raw(",").key("council_need").num(int64(councilNeed())).
		raw(",").key("base_bond").num(BaseBond).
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
		if i > 0 {
			w.raw(",")
		}
		w.pageSummary(pages[s])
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

func (w *jw) bonds(r *Ruling) {
	w.raw("[")
	for i, b := range r.Bonds {
		if i > 0 {
			w.raw(",")
		}
		w.raw("{").key("who").str(string(b.Who)).
			raw(",").key("side").str(statusName(outcomeOf(b.Fact))).
			raw(",").key("amount").num(b.Amount).
			raw(",").key("paid").num(b.Paid).
			raw(",").key("correction").str(b.Correction).
			raw("}")
	}
	w.raw("]")
}

func apiClaim(id int) string {
	c := getClaim(id)
	if c == nil {
		return `{"error":"no such claim"}`
	}
	w := &jw{}
	w.raw("{").key("now").num(time.Now().Unix()).raw(",").key("claim")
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
	w.raw("],").key("bonds")
	if c.Ruling != nil {
		w.bonds(c.Ruling)
	} else {
		w.raw("[]")
	}
	w.raw(",").key("votes").raw("[")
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
	w.raw("{").key("page")
	w.pageSummary(p)
	w.raw(",").key("body").str(p.Body).
		raw(",").key("author").str(string(p.Author)).
		raw("}")
	return w.b.String()
}

func (w *jw) statsJSON(a address) {
	st := stats[a]
	if st == nil {
		st = &Stats{}
	}
	w.raw("{").key("settled").num(int64(st.Settled)).
		raw(",").key("correct").num(int64(st.Correct)).
		raw(",").key("truth_score").num(TruthScore(stats[a])).
		raw(",").key("profit").num(st.Profit).
		raw(",").key("rulings_won").num(int64(st.RulingsWon)).
		raw(",").key("rulings_lost").num(int64(st.RulingsLost)).
		raw(",").key("sources").num(int64(st.Sources)).
		raw(",").key("proposed").num(int64(st.Proposed)).
		raw(",").key("streak").num(int64(st.Streak)).
		raw(",").key("best_streak").num(int64(st.BestStreak)).
		raw(",").key("last_daily").num(st.LastDaily).
		raw("}")
}

func apiPlayer(who address) string {
	t := time.Now().Unix()
	w := &jw{}
	w.raw("{").key("who").str(string(who)).
		raw(",").key("now").num(t).
		raw(",").key("joined").bool(joined[who]).
		raw(",").key("points").num(balances[who]).
		raw(",").key("net_worth").num(netWorth(who)).
		raw(",").key("council").bool(council[who]).
		raw(",").key("season").str(seasonOf(t)).
		raw(",").key("season_score").num(seasons[seasonOf(t)][who]).
		raw(",").key("stats")
	w.statsJSON(who)
	w.raw(",").key("positions").raw("[")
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
			raw(",").key("cost").num(p.Cost).
			raw(",").key("collected").bool(p.Collected).
			raw(",").key("value").num(c.valueOf(p)).
			raw(",").key("status").str(statusName(c.Status)).
			raw("}")
	}
	w.raw("]}")
	return w.b.String()
}

type lbRow struct {
	who   address
	score int64
}

func sortRows(rows []lbRow, n int) []lbRow {
	for i := 1; i < len(rows); i++ { // insertion sort, highest first
		for j := i; j > 0 && rows[j].score > rows[j-1].score; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > n {
		rows = rows[:n]
	}
	return rows
}

// topPlayers ranks by net worth; guests and wallets apart.
func topPlayers(n int, guests bool) []lbRow {
	rows := []lbRow{}
	for _, a := range players {
		if isGuest(a) == guests {
			rows = append(rows, lbRow{a, netWorth(a)})
		}
	}
	return sortRows(rows, n)
}

// topSeason ranks everyone by realized profit this season.
func topSeason(key string, n int) []lbRow {
	rows := []lbRow{}
	for a, v := range seasons[key] {
		rows = append(rows, lbRow{a, v})
	}
	return sortRows(rows, n)
}

func (w *jw) rows(rows []lbRow) {
	w.raw("[")
	for i, r := range rows {
		if i > 0 {
			w.raw(",")
		}
		w.raw("{").key("who").str(string(r.who)).
			raw(",").key("score").num(r.score).
			raw(",").key("truth_score").num(TruthScore(stats[r.who])).
			raw("}")
	}
	w.raw("]")
}

func apiLeaderboard() string {
	key := seasonOf(time.Now().Unix())
	w := &jw{}
	w.raw("{").key("season").str(key).raw(",").key("season_top")
	w.rows(topSeason(key, 20))
	w.raw(",").key("wallets")
	w.rows(topPlayers(20, false))
	w.raw(",").key("guests")
	w.rows(topPlayers(20, true))
	w.raw(",").key("past_seasons").raw("[")
	i := 0
	for k := range seasons {
		if k == key {
			continue
		}
		top := topSeason(k, 1)
		if len(top) == 0 {
			continue
		}
		if i > 0 {
			w.raw(",")
		}
		i++
		w.raw("{").key("season").str(k).raw(",").key("winner").str(string(top[0].who)).raw(",").key("score").num(top[0].score).raw("}")
	}
	w.raw("]}")
	return w.b.String()
}

// apiRulings lists every claim that has had a ruling, newest first.
func apiRulings() string {
	w := &jw{}
	w.raw("{").key("now").num(time.Now().Unix()).raw(",").key("rulings").raw("[")
	n := 0
	for i := len(claims) - 1; i >= 0; i-- {
		c := claims[i]
		if c.Ruling == nil {
			continue
		}
		if n > 0 {
			w.raw(",")
		}
		n++
		w.raw("{").key("claim")
		w.claimSummary(c)
		w.raw(",").key("bonds")
		w.bonds(c.Ruling)
		w.raw("}")
	}
	w.raw("]}")
	return w.b.String()
}

func renderAPI(path string) string {
	switch {
	case path == "state":
		return apiState()
	case path == "leaderboard":
		return apiLeaderboard()
	case path == "rulings":
		return apiRulings()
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
