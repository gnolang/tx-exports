package cairnlight

import (
	"net/url"
	"strings"

	"gno.land/p/nt/mux/v0"
)

// Render serves every page of the realm in gnoweb:
//
//	(home)            the search box, counts, recent cards, unanswered questions
//	card/<id>         one card with its code, test and proof
//	err/<fingerprint> cards and questions filed under an errfp key
//	search?q=         a pasted error, an errfp key or a tag
//	u/<address>       one account's reputation, cards and questions
//	unanswered        questions with no linked card
//	bounties          open proof-bounties
//	bench             Cairnlight-Bench results
//	drift/<a>..<b>    cards whose verdict changed between two Gno releases
//
// The path is attacker-controlled. Nothing from it is written to the page
// except through the sanitizers in render_util.gno, and ids are parsed to
// numbers first. The router is built on each call rather than kept in state.
func Render(path string) string {
	r := mux.NewRouter()
	r.HandleFunc("", func(w *mux.ResponseWriter, _ *mux.Request) { w.Write(homePage()) })
	r.HandleFunc("card/{id}", func(w *mux.ResponseWriter, req *mux.Request) {
		w.Write(cardPage(req.GetVar("id")))
	})
	r.HandleFunc("err/*", func(w *mux.ResponseWriter, req *mux.Request) {
		w.Write(errPage(req.GetVar("*"), pageOf(req.Query.Get("page"))))
	})
	r.HandleFunc("search", func(w *mux.ResponseWriter, req *mux.Request) {
		w.Write(searchPage(req.Query.Get("q"), pageOf(req.Query.Get("page"))))
	})
	r.HandleFunc("u/{addr}", func(w *mux.ResponseWriter, req *mux.Request) {
		w.Write(userPage(req.GetVar("addr")))
	})
	r.HandleFunc("unanswered", func(w *mux.ResponseWriter, req *mux.Request) {
		w.Write(unansweredPage(pageOf(req.Query.Get("page"))))
	})
	r.HandleFunc("drift", func(w *mux.ResponseWriter, _ *mux.Request) { w.Write(driftPage("")) })
	r.HandleFunc("drift/*", func(w *mux.ResponseWriter, req *mux.Request) { w.Write(driftPage(req.GetVar("*"))) })
	r.HandleFunc("bench", func(w *mux.ResponseWriter, _ *mux.Request) { w.Write(benchPage()) })
	r.HandleFunc("bounties", func(w *mux.ResponseWriter, _ *mux.Request) { w.Write(bountiesPage()) })
	r.SetNotFoundHandler(func(w *mux.ResponseWriter, _ *mux.Request) {
		w.Write("# Not found\n\nNothing lives at that address. " + link("Back to the front page", "") + "\n")
	})
	return r.Render(path)
}

// fpPage is the page for a fingerprint key. Each segment is escaped, the
// slash that separates the class from its subject is kept.
func fpPage(fp string) string {
	parts := strings.Split(fp, "/")
	for i, p := range parts {
		parts[i] = url.PathEscape(p)
	}
	return "err/" + strings.Join(parts, "/")
}

func searchForm(value string) string {
	v := ""
	if value != "" {
		v = ` value="` + attr(value) + `"`
	}
	return "<gno-form path=\"search\">\n" +
		"  <gno-input name=\"q\" type=\"text\" placeholder=\"Paste an error from gno, a fingerprint (gno:...) or a tag\"" + v + " />\n" +
		"</gno-form>\n"
}

// attr makes text safe inside a double-quoted HTML attribute.
func attr(s string) string {
	var b strings.Builder
	for i := 0; i < len(s) && i < maxErrText; i++ {
		c := s[i]
		if c == '"' || c == '<' || c == '>' || c == '&' || c == '\'' || c < 0x20 || c == 0x7f {
			b.WriteString("&#")
			b.WriteString(itoa(int(c)))
			b.WriteString(";")
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}

func homePage() string {
	out := "# Cairnlight\n\n" +
		"Gno fixes that were actually run: each card holds the broken code, the fixed code and a test, and counts as proven once two other accounts have run it and put a stake behind the result.\n\n" +
		searchForm("") + "\n" +
		itoa(CardCount()) + " cards, " + itoa(ProvenCount()) + " proven on a past or current release, " + itoa(QuestionCount()) + " questions. Attestations count for " + inline(targetVersion) + ".\n\n"

	out += "## Recent cards\n\n"
	recent := recentCards(5)
	if len(recent) == 0 {
		out += "None yet.\n\n"
	}
	for _, id := range recent {
		out += cardRow(id)
	}

	out += "\n## Waiting for a fix\n\n"
	open := openQuestions(5, 0)
	if len(open) == 0 {
		out += "No unanswered questions.\n"
	}
	for _, id := range open {
		out += questionRow(id)
	}
	if len(open) > 0 {
		out += "\n" + link("All unanswered questions", "unanswered") + "\n"
	}
	return out
}

func cardRow(id uint64) string {
	c, ok := GetCard(id)
	if !ok {
		return ""
	}
	return "- " + link(inline(c.Title), "card/"+itoa(int(id))) + " · " + statusLabel(c) + "\n"
}

func questionRow(id uint64) string {
	q, ok := GetQuestion(id)
	if !ok {
		return ""
	}
	n := len(q.CardIDs)
	return "- " + inline(q.Title) + " · " + itoa(n) + " linked " + plural(n, "card", "cards") + "\n"
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// recentCards returns the newest n card ids.
func recentCards(n int) []uint64 {
	out := []uint64{}
	cards.ReverseIterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*Card).ID)
		return len(out) >= n
	})
	return out
}

// openQuestions returns up to limit ids of questions with no linked card,
// newest first, after skipping skip of them. It reads at most maxScan questions.
func openQuestions(limit, skip int) []uint64 {
	out := []uint64{}
	seen, scanned := 0, 0
	questions.ReverseIterate("", "", func(_ string, v any) bool {
		scanned++
		if q := v.(*Question); len(q.CardIDs) == 0 {
			if seen >= skip {
				out = append(out, q.ID)
			}
			seen++
		}
		return len(out) >= limit || scanned >= maxScan
	})
	return out
}

func unansweredPage(page int) string {
	out := "# Waiting for a fix\n\nQuestions nobody has linked a card to yet.\n\n"
	ids := openQuestions(pageSize+1, (page-1)*pageSize)
	more := len(ids) > pageSize
	if more {
		ids = ids[:pageSize]
	}
	if len(ids) == 0 {
		return out + "None.\n\n" + link("Back", "") + "\n"
	}
	for _, id := range ids {
		out += questionRow(id)
	}
	out += "\n"
	if page > 1 {
		out += link("previous", "unanswered?page="+itoa(page-1)) + " · "
	}
	if more {
		out += link("next", "unanswered?page="+itoa(page+1))
	}
	return out + "\n"
}

func errPage(fp string, page int) string {
	if d, err := url.PathUnescape(fp); err == nil {
		fp = d
	}
	if fp == "" || len(fp) > maxFingerprintLen {
		return "# Not found\n\n" + link("Back to the front page", "") + "\n"
	}
	out := "# " + inline(fp) + "\n\n" + bountyLine(fp)
	ids := CardIDsFor(fp, maxListLimit)
	out += "## Fixes\n\n"
	if len(ids) == 0 {
		out += "No card is filed under this key yet.\n"
	}
	for _, id := range slice(ids, page) {
		out += cardRow(id)
	}
	out += pager(page, len(ids), fpPage(fp))

	qs := QuestionIDsFor(fp, 5)
	if len(qs) > 0 {
		out += "\n## Questions under this key\n\n"
		for _, id := range qs {
			out += questionRow(id)
		}
	}
	return out + "\n" + link("Back to the front page", "") + "\n"
}

func userPage(addrText string) string {
	a := address(addrText)
	if !a.IsValid() {
		return "# Not found\n\n" + link("Back to the front page", "") + "\n"
	}
	out := "# " + a.String() + "\n\n"
	out += "Reputation: " + itoa(Reputation(a)) + "\n\n"
	out += "## Cards\n\n"
	ids := CardIDsByAuthor(a, 10)
	if len(ids) == 0 {
		out += "None.\n"
	}
	for _, id := range ids {
		out += cardRow(id)
	}
	out += "\n## Questions\n\n"
	qs := QuestionIDsByAuthor(a, 10)
	if len(qs) == 0 {
		out += "None.\n"
	}
	for _, id := range qs {
		out += questionRow(id)
	}
	return out + "\n" + link("Back to the front page", "") + "\n"
}
