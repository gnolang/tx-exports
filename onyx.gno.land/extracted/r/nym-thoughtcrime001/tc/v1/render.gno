package tc

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nym-thoughtcrime001/tc/storage"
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
	s := "# Thoughtcrime\n*Decentralized discussion beyond centralized control.*\n\n[Home](" + realmPath + ") · [New](" + realmPath + "?sort=new) · [Top](" + realmPath + "?sort=top)"
	tags, _ := storage.TopTags(TopTagsShown)
	if len(tags) > 0 {
		s += " ·"
	}
	for _, g := range tags {
		s += " " + tagLink(g)
	}
	return s + "\n\n---\n"
}

func tagLink(g string) string { return "[`#" + g + "`](" + realmPath + ":tag/" + g + ")" }

func threadRow(t *storage.Thread) string {
	tags := ""
	for _, g := range t.Tags {
		tags += " " + tagLink(g)
	}
	return ufmt.Sprintf("- **[%s](%s:t/%d)** — %s · %s · score %d · %d replies%s\n",
		esc(t.Title), realmPath, t.ID, who(t.Author), ts(t.Created), t.Score, t.ReplyCount(), tags)
}

func rows(list []*storage.Thread, empty string) string {
	if len(list) == 0 {
		return empty + "\n"
	}
	s := ""
	for _, t := range list {
		s += threadRow(t)
	}
	return s
}

func listPage(title, base, tag string, q map[string]string) string {
	sortBy := normSort(q["sort"])
	page, _ := strconv.Atoi(q["page"])
	list, p, pages, _ := listThreads(tag, sortBy, page)
	s := header() + "## " + title + "\n\n" + rows(list, "_No threads yet._")
	s += nav(base, p, pages, "&sort="+sortBy)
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
	t := storage.GetThread(id)
	if t == nil {
		return header() + "Thread not found.\n"
	}
	s := header() + "## " + esc(t.Title) + "\n"
	for i, g := range t.Tags {
		if i > 0 {
			s += " "
		}
		s += tagLink(g)
	}
	s += "\n\n" + renderPost(t.Author, t.Created, t.Score, t.Tips, t.Body)
	s += ufmt.Sprintf("### Replies (%d)\n\n", t.ReplyCount())
	sortBy := normSort(q["sort"])
	page, _ := strconv.Atoi(q["page"])
	list, p, pages := listReplies(t, sortBy, page)
	for _, r := range list {
		s += ufmt.Sprintf("**#%d** ", r.ID)
		if qr := t.Reply(r.QuoteOf); qr != nil {
			s += ufmt.Sprintf("(re #%d)\n\n%s\n\n", qr.ID, quote(esc(DisplayName(qr.Author))+": "+esc(snippet(qr.Body))))
		}
		s += renderPost(r.Author, r.Created, r.Score, r.Tips, r.Body) + "---\n"
	}
	sortArg := ""
	if sortBy == "top" {
		sortArg = "&sort=top"
	}
	return s + nav(ufmt.Sprintf(realmPath+":t/%d", id), p, pages, sortArg)
}

func renderUser(addr string, q map[string]string) string {
	s := header() + "## " + esc(DisplayName(address(addr))) + "\n`" + addr + "`\n\n"
	if _, b := storage.GetProfile(addr); b != "" {
		s += esc(b) + "\n\n"
	}
	page, _ := strconv.Atoi(q["page"])
	list, p, pages := listUser(addr, page)
	return s + "### Threads\n\n" + rows(list, "_none_") + nav(realmPath+":u/"+addr, p, pages, "")
}

func renderSearch(qs string) string {
	qs = strings.ToLower(strings.TrimSpace(qs))
	s := header() + "## Search: " + esc(qs) + "\n\n"
	if qs == "" {
		return s + "Use `:search?q=term`.\n"
	}
	return s + rows(search(qs), "_no results_")
}

// Render implements the gnoweb entry point.
//
//	""            all threads (?sort=new|top&page=N)
//	tag/<tag>     threads with a tag (?sort=new|top&page=N)
//	t/<id>        a thread with replies (?sort=top&page=N)
//	u/<address>   a profile (?page=N)
//	search?q=...  naive text search
func Render(path string) string {
	p, q := splitQuery(path)
	switch {
	case p == "":
		return listPage("All threads", realmPath, "", q)
	case strings.HasPrefix(p, "tag/"):
		g := strings.TrimPrefix(p, "tag/")
		if !validTag(g) {
			return header() + "Invalid tag.\n"
		}
		return listPage("Tag: #"+esc(g), realmPath+":tag/"+g, g, q)
	case strings.HasPrefix(p, "t/"):
		id, _ := strconv.Atoi(strings.TrimPrefix(p, "t/"))
		return renderThread(id, q)
	case strings.HasPrefix(p, "u/"):
		return renderUser(strings.TrimPrefix(p, "u/"), q)
	case p == "search":
		return renderSearch(q["q"])
	}
	return header() + "Not found.\n"
}
