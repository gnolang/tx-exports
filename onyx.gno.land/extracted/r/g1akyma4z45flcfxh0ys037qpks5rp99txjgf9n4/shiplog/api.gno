package shiplog

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
)

// The JSON API lives under Render("api/..."), so any client can read it with
// a plain vm/qrender query: no indexer and no backend needed. The Shiplog web
// app is built on it.

const (
	apiMaxLimit = 50
	heatDays    = 140 // 20 weeks
)

func registerAPI() {
	router.HandleFunc("api/stats", apiStats)
	router.HandleFunc("api/meta", apiMeta)
	router.HandleFunc("api/projects", apiProjects)
	router.HandleFunc("api/project/{slug}", apiProject)
	router.HandleFunc("api/releases/{slug}", apiReleases)
	router.HandleFunc("api/release/{slug}/{n}", apiRelease)
	router.HandleFunc("api/feed", apiFeed)
	router.HandleFunc("api/builder/{addr}", apiBuilder)
}

// ---- Handlers ----

func apiStats(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	weekAgo := padInt(int(now.Unix()/86400) - 6)
	week := 0
	globalDay.Iterate(weekAgo, "", func(_ string, v any) bool {
		week += v.(int)
		return false
	})
	res.Write(obj(
		"projects", jInt(projects.Size()),
		"releases", jInt(feed.Size()),
		"builders", jInt(builders.Size()),
		"reactions", jInt(totalReactions),
		"tips", jInt64(totalTips),
		"releasesThisWeek", jInt(week),
		"heat", heatJSON(globalDay, now),
	))
}

func apiMeta(res *mux.ResponseWriter, req *mux.Request) {
	var ach []string
	for _, a := range allAchievements {
		ach = append(ach, achievementJSON(a))
	}
	res.Write(obj(
		"realm", jStr("gno.land"+basePath),
		"categories", strArr(categories),
		"kinds", strArr(kinds),
		"reactions", strArr(reactionKinds),
		"achievements", arr(ach),
		"repo", jStr(repoURL),
	))
}

// api/projects?category=&q=&sort=trending|new|streak|supported|releases&offset=&limit=
func apiProjects(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	category := req.Query.Get("category")
	q := strings.ToLower(strings.TrimSpace(req.Query.Get("q")))
	sortBy := req.Query.Get("sort")
	offset, limit := pageArgs(req, 24)

	var list []rankedProject
	projects.IterateByOffset(0, maxScan, func(_ string, v any) bool {
		p := v.(*Project)
		if category != "" && p.Category != category {
			return false
		}
		if q != "" && !strings.Contains(strings.ToLower(p.Slug+" "+p.Name+" "+p.Tagline), q) {
			return false
		}
		list = append(list, rankedProject{p: p, info: p.info(now), recent: p.recentReleases(now, 14)})
		return false
	})
	sortProjects(list, sortBy)

	total := len(list)
	var items []string
	for i := offset; i < total && i < offset+limit; i++ {
		items = append(items, projectJSON(list[i].p, list[i].info))
	}
	res.Write(obj("total", jInt(total), "items", arr(items)))
}

// api/project/{slug}?viewer=g1...
func apiProject(res *mux.ResponseWriter, req *mux.Request) {
	p, ok := projects.Get(req.GetVar("slug")).(*Project)
	if !ok {
		res.Write(apiError("project not found"))
		return
	}
	now := time.Now()
	viewer := viewerOf(req)

	var maint []string
	p.maintainers.Iterate("", "", func(k string, _ any) bool {
		maint = append(maint, k)
		return false
	})
	var road []string
	p.roadmap.Iterate("", "", func(_ string, v any) bool {
		road = append(road, roadmapJSON(v.(*RoadmapItem)))
		return false
	})

	following, canPost := false, false
	if viewer != "" {
		following = follows.Has(viewer.String() + "/" + p.Slug)
		canPost = p.canPost(viewer)
	}
	res.Write(obj(
		"project", projectJSON(p, p.info(now)),
		"maintainers", strArr(maint),
		"roadmap", arr(road),
		"heat", heatJSON(p.days, now),
		"following", jBool(following),
		"canPost", jBool(canPost),
	))
}

// api/releases/{slug}?offset=&limit=&viewer=
func apiReleases(res *mux.ResponseWriter, req *mux.Request) {
	p, ok := projects.Get(req.GetVar("slug")).(*Project)
	if !ok {
		res.Write(apiError("project not found"))
		return
	}
	offset, limit := pageArgs(req, 20)
	viewer := viewerOf(req)
	var items []string
	p.releases.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, releaseJSON(p, v.(*Release), viewer))
		return false
	})
	res.Write(obj("total", jInt(p.releases.Size()), "items", arr(items)))
}

// api/release/{slug}/{n}?viewer=
func apiRelease(res *mux.ResponseWriter, req *mux.Request) {
	p, ok := projects.Get(req.GetVar("slug")).(*Project)
	if !ok {
		res.Write(apiError("project not found"))
		return
	}
	n, err := strconv.Atoi(req.GetVar("n"))
	r := p.release(n)
	if err != nil || r == nil {
		res.Write(apiError("release not found"))
		return
	}
	res.Write(obj("release", releaseJSON(p, r, viewerOf(req)), "project", projectJSON(p, p.info(time.Now()))))
}

// api/feed?offset=&limit=&viewer=&following=g1...&kind=
// With following set, only projects that address follows are included.
func apiFeed(res *mux.ResponseWriter, req *mux.Request) {
	offset, limit := pageArgs(req, 20)
	viewer := viewerOf(req)
	kind := req.Query.Get("kind")
	var followed *avl.Tree
	if f := address(req.Query.Get("following")); f != "" && f.IsValid() {
		followed = avl.NewTree()
		prefix := f.String() + "/"
		follows.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
			followed.Set(strings.TrimPrefix(k, prefix), true)
			return false
		})
	}

	var items []string
	skipped, scanned := 0, 0
	feed.ReverseIterate("", "", func(_ string, v any) bool {
		scanned++
		if scanned > 2000 {
			return true
		}
		e := v.(feedEntry)
		if followed != nil && !followed.Has(e.slug) {
			return false
		}
		p := mustProject(e.slug)
		r := p.release(e.n)
		if kind != "" && r.Kind != kind {
			return false
		}
		if skipped < offset {
			skipped++
			return false
		}
		items = append(items, releaseJSON(p, r, viewer))
		return len(items) >= limit
	})
	res.Write(obj("items", arr(items)))
}

// api/builder/{addr}
func apiBuilder(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write(apiError("invalid address"))
		return
	}
	now := time.Now()
	b, _ := GetBuilder(addr)
	prefix := addr.String() + "/"

	var owned []string
	byOwner.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		p := mustProject(strings.TrimPrefix(k, prefix))
		owned = append(owned, projectJSON(p, p.info(now)))
		return false
	})
	var following []string
	follows.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		following = append(following, strings.TrimPrefix(k, prefix))
		return false
	})
	var ach []string
	for _, a := range earned(b) {
		ach = append(ach, jStr(a.ID))
	}
	res.Write(obj(
		"address", jStr(addr.String()),
		"joined", jInt(b.Joined),
		"shipped", jInt(b.Shipped),
		"reactions", jInt(b.Reactions),
		"received", jInt64(b.Received),
		"given", jInt64(b.Given),
		"bestStreak", jInt(b.BestStreak),
		"achievements", arr(ach),
		"projects", arr(owned),
		"following", strArr(following),
	))
}

// ---- Sorting ----

type rankedProject struct {
	p      *Project
	info   ProjectInfo
	recent int // releases in the last 14 days
}

func sortProjects(list []rankedProject, by string) {
	less := func(a, b rankedProject) bool { // trending
		sa := a.recent*5 + a.info.Reactions + a.info.Followers*2 + a.info.WeekStreak*3
		sb := b.recent*5 + b.info.Reactions + b.info.Followers*2 + b.info.WeekStreak*3
		if sa != sb {
			return sa > sb
		}
		return a.info.LastShipped.After(b.info.LastShipped)
	}
	switch by {
	case "new":
		less = func(a, b rankedProject) bool { return a.info.Created.After(b.info.Created) }
	case "streak":
		less = func(a, b rankedProject) bool {
			if a.info.WeekStreak != b.info.WeekStreak {
				return a.info.WeekStreak > b.info.WeekStreak
			}
			return a.info.Releases > b.info.Releases
		}
	case "supported":
		less = func(a, b rankedProject) bool {
			if a.info.Tips != b.info.Tips {
				return a.info.Tips > b.info.Tips
			}
			return a.info.Reactions > b.info.Reactions
		}
	case "releases":
		less = func(a, b rankedProject) bool { return a.info.Releases > b.info.Releases }
	case "updated":
		less = func(a, b rankedProject) bool { return a.info.LastShipped.After(b.info.LastShipped) }
	}
	sort.Sort(projectSorter{list, less})
}

type projectSorter struct {
	list []rankedProject
	less func(a, b rankedProject) bool
}

func (s projectSorter) Len() int           { return len(s.list) }
func (s projectSorter) Swap(i, j int)      { s.list[i], s.list[j] = s.list[j], s.list[i] }
func (s projectSorter) Less(i, j int) bool { return s.less(s.list[i], s.list[j]) }

// recentReleases counts releases in the last `days` days.
func (p *Project) recentReleases(now time.Time, days int) int {
	start := padInt(int(now.Unix()/86400) - days + 1)
	n := 0
	p.days.Iterate(start, "", func(_ string, v any) bool {
		n += v.(int)
		return false
	})
	return n
}

// ---- JSON encoders ----

func projectJSON(p *Project, pi ProjectInfo) string {
	latest := "null"
	if pi.Releases > 0 {
		r := p.release(pi.Releases)
		latest = obj("n", jInt(r.N), "version", jStr(r.Version), "kind", jStr(r.Kind), "title", jStr(r.Title), "at", jTime(r.At))
	}
	return obj(
		"slug", jStr(p.Slug),
		"name", jStr(p.Name),
		"tagline", jStr(p.Tagline),
		"link", jStr(p.Link),
		"category", jStr(p.Category),
		"owner", jStr(p.Owner.String()),
		"realmPath", jStr(p.RealmPath),
		"created", jTime(p.Created),
		"releases", jInt(pi.Releases),
		"followers", jInt(pi.Followers),
		"reactions", jInt(pi.Reactions),
		"tips", jInt64(pi.Tips),
		"streak", jInt(pi.WeekStreak),
		"bestStreak", jInt(pi.BestStreak),
		"lastShipped", jTime(pi.LastShipped),
		"latest", latest,
	)
}

func releaseJSON(p *Project, r *Release, viewer address) string {
	var counts []string
	var mine []string
	for i, k := range reactionKinds {
		counts = append(counts, k, jInt(r.Reactions[i]))
		if viewer != "" && reacted.Has(p.Slug+"/"+strconv.Itoa(r.N)+"/"+viewer.String()+"/"+k) {
			mine = append(mine, k)
		}
	}
	return obj(
		"slug", jStr(p.Slug),
		"projectName", jStr(p.Name),
		"category", jStr(p.Category),
		"n", jInt(r.N),
		"version", jStr(r.Version),
		"kind", jStr(r.Kind),
		"title", jStr(r.Title),
		"notes", jStr(r.Notes),
		"link", jStr(r.Link),
		"author", jStr(r.Author.String()),
		"realmPath", jStr(r.RealmPath),
		"at", jTime(r.At),
		"height", jInt64(r.Height),
		"reactions", obj(counts...),
		"mine", strArr(mine),
		"tips", jInt64(r.Tips),
	)
}

func roadmapJSON(item *RoadmapItem) string {
	return obj(
		"id", jInt(item.ID),
		"title", jStr(item.Title),
		"created", jTime(item.Created),
		"done", jBool(item.Done),
		"shippedIn", jInt(item.ShippedIn),
		"doneAt", jTime(item.DoneAt),
	)
}

func achievementJSON(a Achievement) string {
	return obj("id", jStr(a.ID), "emoji", jStr(a.Emoji), "name", jStr(a.Name), "desc", jStr(a.Desc))
}

// heatJSON returns release counts per day for the last heatDays days,
// oldest first, with the unix day of the first entry.
func heatJSON(days *avl.Tree, now time.Time) string {
	today := int(now.Unix() / 86400)
	first := today - heatDays + 1
	counts := make([]int, heatDays)
	days.Iterate(padInt(first), padInt(today+1), func(k string, v any) bool {
		d, _ := strconv.Atoi(k)
		counts[d-first] = v.(int)
		return false
	})
	var b strings.Builder
	b.WriteString("[")
	for i, c := range counts {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Itoa(c))
	}
	b.WriteString("]")
	return obj("firstDay", jInt(first), "counts", b.String())
}

// ---- Tiny JSON writer ----

// obj builds a JSON object from key, raw-value pairs.
func obj(kv ...string) string {
	var b strings.Builder
	b.WriteString("{")
	for i := 0; i+1 < len(kv); i += 2 {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jStr(kv[i]))
		b.WriteString(":")
		b.WriteString(kv[i+1])
	}
	b.WriteString("}")
	return b.String()
}

// arr builds a JSON array from raw values.
func arr(items []string) string {
	return "[" + strings.Join(items, ",") + "]"
}

func strArr(items []string) string {
	out := make([]string, len(items))
	for i, s := range items {
		out[i] = jStr(s)
	}
	return arr(out)
}

func jInt(n int) string     { return strconv.Itoa(n) }
func jInt64(n int64) string { return strconv.FormatInt(n, 10) }

func jBool(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

// jTime is a unix timestamp in seconds, or 0 for the zero time.
func jTime(t time.Time) string {
	if t.IsZero() {
		return "0"
	}
	return strconv.FormatInt(t.Unix(), 10)
}

const hexDigits = "0123456789abcdef"

// jStr encodes a string as a JSON string literal.
func jStr(s string) string {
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
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte(hexDigits[c>>4])
			b.WriteByte(hexDigits[c&0xf])
		case c == '<':
			// Keeps the JSON inert if it is ever shown as HTML or markdown.
			b.WriteString(`\u003c`)
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func apiError(msg string) string {
	return obj("error", jStr(msg))
}

func pageArgs(req *mux.Request, def int) (offset, limit int) {
	offset, _ = strconv.Atoi(req.Query.Get("offset"))
	if offset < 0 {
		offset = 0
	}
	limit, _ = strconv.Atoi(req.Query.Get("limit"))
	if limit <= 0 {
		limit = def
	}
	if limit > apiMaxLimit {
		limit = apiMaxLimit
	}
	return offset, limit
}

func viewerOf(req *mux.Request) address {
	v := address(req.Query.Get("viewer"))
	if v == "" || !v.IsValid() {
		return ""
	}
	return v
}
