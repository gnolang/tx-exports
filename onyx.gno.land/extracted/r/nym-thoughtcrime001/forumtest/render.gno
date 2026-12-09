package forumtest

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

// esc neutralizes markdown/HTML control characters in single-line fields.
func esc(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;",
		"*", "\\*", "_", "\\_", "`", "\\`", "|", "\\|", "\n", " ", "\r", " ")
	return r.Replace(s)
}

func ts(u int64) string { return time.Unix(u, 0).UTC().Format("2006-01-02 15:04 UTC") }

func who(a address) string {
	return "[" + esc(DisplayName(a)) + "](" + realmPath + ":u/" + a.String() + ")"
}

func splitQuery(path string) (string, map[string]string) {
	q := map[string]string{}
	i := strings.Index(path, "?")
	if i < 0 {
		return strings.Trim(path, "/"), q
	}
	for _, kv := range strings.Split(path[i+1:], "&") {
		p := strings.SplitN(kv, "=", 2)
		if len(p) == 2 {
			q[p[0]] = p[1]
		}
	}
	return strings.Trim(path[:i], "/"), q
}

func pageOf(q map[string]string, total int) (page, pages int) {
	pages = (total + PageSize - 1) / PageSize
	if pages == 0 {
		pages = 1
	}
	page, _ = strconv.Atoi(q["page"])
	if page < 1 {
		page = 1
	}
	if page > pages {
		page = pages
	}
	return
}

func nav(base string, page, pages int, extra string) string {
	if pages <= 1 {
		return ""
	}
	s := "\n"
	if page > 1 {
		s += ufmt.Sprintf("[← prev](%s?page=%d%s) ", base, page-1, extra)
	}
	s += ufmt.Sprintf("page %d/%d", page, pages)
	if page < pages {
		s += ufmt.Sprintf(" [next →](%s?page=%d%s)", base, page+1, extra)
	}
	return s + "\n"
}

func header() string {
	s := "# Thoughtcrime\n*Decentralized discussion beyond centralized control.*\n\n[Home](" + realmPath + ") · [New](" + realmPath + "?sort=new) · [Top](" + realmPath + "?sort=top) · "
	for _, c := range categories {
		s += "[" + c + "](" + realmPath + ":c/" + c + ") "
	}
	return s + "\n\n---\n"
}

func sorted(list []*Thread, sortBy string) []*Thread {
	out := make([]*Thread, len(list))
	copy(out, list)
	if sortBy == "top" {
		sort.Sort(&byFn{n: len(out), swap: func(i, j int) { out[i], out[j] = out[j], out[i] }, less: func(i, j int) bool {
			return out[i].Score > out[j].Score || (out[i].Score == out[j].Score && out[i].ID > out[j].ID)
		}})
	} else {
		sort.Sort(&byFn{n: len(out), swap: func(i, j int) { out[i], out[j] = out[j], out[i] }, less: func(i, j int) bool { return out[i].ID > out[j].ID }})
	}
	return out
}

func threadRow(t *Thread) string {
	tags := ""
	for _, g := range t.Tags {
		tags += " [`#" + g + "`](" + realmPath + ":tag/" + g + ")"
	}
	return ufmt.Sprintf("- **[%s](%s:t/%d)** — %s · %s · %s · score %d · %d replies%s\n",
		esc(t.Title), realmPath, t.ID, "["+t.Category+"]("+realmPath+":c/"+t.Category+")", who(t.Author), ts(t.Created), t.Score, len(t.Replies), tags)
}

func listPage(title, base string, list []*Thread, q map[string]string) string {
	sortBy := q["sort"]
	if sortBy != "top" {
		sortBy = "new"
	}
	list = sorted(list, sortBy)
	page, pages := pageOf(q, len(list))
	s := header() + "## " + title + "\n\n"
	if len(list) == 0 {
		s += "_No threads yet._\n"
	}
	lo := (page - 1) * PageSize
	hi := lo + PageSize
	if hi > len(list) {
		hi = len(list)
	}
	for _, t := range list[lo:hi] {
		s += threadRow(t)
	}
	s += nav(base, page, pages, "&sort="+sortBy)
	return s + "\n---\n" + footer()
}

func footer() string {
	return ufmt.Sprintf("Write: `CreateThread` (%s ugnot), `Reply` (%s ugnot), `Vote`, `Tip`, `SetNickname`, `SetBio` — via gnokey or a wallet.\n",
		strconv.FormatInt(feeThread(), 10), strconv.FormatInt(feeReply(), 10))
}

func renderPost(author address, created int64, score int, tips int64, body string) string {
	s := ufmt.Sprintf("%s · %s · score %d", who(author), ts(created), score)
	if tips > 0 {
		s += ufmt.Sprintf(" · tips %d ugnot", tips)
	}
	return s + "\n\n" + body + "\n\n"
}

func quote(body string) string {
	lines := strings.Split(body, "\n")
	for i, l := range lines {
		lines[i] = "> " + l
	}
	return strings.Join(lines, "\n")
}

func renderThread(id int, q map[string]string) string {
	if id < 1 || id > len(threads) {
		return header() + "Thread not found.\n"
	}
	t := threads[id-1]
	s := header() + "## " + esc(t.Title) + "\n"
	s += "[" + t.Category + "](" + realmPath + ":c/" + t.Category + ")"
	for _, g := range t.Tags {
		s += " [`#" + g + "`](" + realmPath + ":tag/" + g + ")"
	}
	s += "\n\n" + renderPost(t.Author, t.Created, t.Score, t.Tips, t.Body)
	s += ufmt.Sprintf("### Replies (%d)\n\n", len(t.Replies))
	list := make([]*Comment, len(t.Replies))
	copy(list, t.Replies)
	if q["sort"] == "top" {
		sort.Sort(&byFn{n: len(list), swap: func(i, j int) { list[i], list[j] = list[j], list[i] }, less: func(i, j int) bool {
			return list[i].Score > list[j].Score || (list[i].Score == list[j].Score && list[i].ID < list[j].ID)
		}})
	}
	page, pages := pageOf(q, len(list))
	lo := (page - 1) * PageSize
	hi := lo + PageSize
	if hi > len(list) {
		hi = len(list)
	}
	for _, r := range list[lo:hi] {
		s += ufmt.Sprintf("**#%d** ", r.ID)
		if r.QuoteOf != 0 {
			qr := t.Replies[r.QuoteOf-1]
			s += ufmt.Sprintf("(re #%d)\n\n%s\n\n", qr.ID, quote(ufmt.Sprintf("%s: %s", esc(DisplayName(qr.Author)), firstLine(qr.Body))))
		}
		s += renderPost(r.Author, r.Created, r.Score, r.Tips, r.Body) + "---\n"
	}
	sortArg := ""
	if q["sort"] == "top" {
		sortArg = "&sort=top"
	}
	s += nav(ufmt.Sprintf(realmPath+":t/%d", id), page, pages, sortArg)
	return s
}

func firstLine(b string) string {
	if i := strings.Index(b, "\n"); i >= 0 {
		b = b[:i]
	}
	if len(b) > 140 {
		b = b[:140] + "…"
	}
	return esc(b)
}

func renderUser(addr string) string {
	s := header() + "## " + esc(DisplayName(address(addr))) + "\n`" + addr + "`\n\n"
	if v := profiles.Get(addr); v != nil {
		if b := v.(*Profile).Bio; b != "" {
			s += esc(b) + "\n\n"
		}
	}
	s += "### Threads\n\n"
	n := 0
	for i := len(threads) - 1; i >= 0; i-- {
		if threads[i].Author.String() == addr {
			s += threadRow(threads[i])
			n++
		}
	}
	if n == 0 {
		s += "_none_\n"
	}
	return s
}

func renderSearch(qs string) string {
	qs = strings.ToLower(strings.TrimSpace(qs))
	s := header() + "## Search: " + esc(qs) + "\n\n"
	if qs == "" {
		return s + "Use `:search?q=term`.\n"
	}
	n := 0
	for i := len(threads) - 1; i >= 0 && n < 50; i-- {
		t := threads[i]
		if strings.Contains(strings.ToLower(t.Title), qs) || strings.Contains(strings.ToLower(t.Body), qs) {
			s += threadRow(t)
			n++
		}
	}
	if n == 0 {
		s += "_no results_\n"
	}
	return s
}

// Render implements the gnoweb entry point.
//
//	""            all threads (?sort=new|top&page=N)
//	c/<category>  threads in a category
//	tag/<tag>     threads with a tag
//	t/<id>        a thread with replies (?sort=top&page=N)
//	u/<address>   a profile
//	search?q=...  naive text search
func Render(path string) string {
	p, q := splitQuery(path)
	switch {
	case p == "":
		return listPage("All threads", realmPath, threads, q)
	case strings.HasPrefix(p, "c/"):
		c := strings.TrimPrefix(p, "c/")
		if !validCategory(c) {
			return header() + "Invalid category.\n"
		}
		var l []*Thread
		for _, t := range threads {
			if t.Category == c {
				l = append(l, t)
			}
		}
		return listPage("Category: "+c, realmPath+":c/"+c, l, q)
	case strings.HasPrefix(p, "tag/"):
		g := strings.TrimPrefix(p, "tag/")
		var l []*Thread
		if v := tagIndex.Get(g); v != nil {
			for _, id := range v.([]int) {
				l = append(l, threads[id-1])
			}
		}
		return listPage("Tag: #"+esc(g), realmPath+":tag/"+g, l, q)
	case strings.HasPrefix(p, "t/"):
		id, _ := strconv.Atoi(strings.TrimPrefix(p, "t/"))
		return renderThread(id, q)
	case strings.HasPrefix(p, "u/"):
		return renderUser(strings.TrimPrefix(p, "u/"))
	case p == "search":
		return renderSearch(q["q"])
	}
	return header() + "Not found.\n"
}

type byFn struct {
	n    int
	swap func(i, j int)
	less func(i, j int) bool
}

func (b *byFn) Len() int           { return b.n }
func (b *byFn) Less(i, j int) bool { return b.less(i, j) }
func (b *byFn) Swap(i, j int)      { b.swap(i, j) }
