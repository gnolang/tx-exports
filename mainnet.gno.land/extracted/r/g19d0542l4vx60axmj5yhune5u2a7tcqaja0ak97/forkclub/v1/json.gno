package forkclub

import (
	"chain/markdown"
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
)

// The JSON API serves the same data as the read functions, as plain JSON
// through Render, so a browser app can read it with one free vm/qrender
// query and no indexer. Every route takes the club in ?club=, which also
// accepts anchor roots ("anchor:<anchor>").
//
//	api/home                          active conversations
//	api/club?club=X                   one lens
//	api/lenses?club=X                 every lens on its conversation
//	api/threads?club=X&before=N&n=N   threads as the lens shows them (excerpts, no bodies)
//	api/thread?club=X&post=N&after=N&n=N
//	                                  one page of a thread, hidden posts marked; bodies
//	                                  are percent-encoded in "bodyPct" (decodeURIComponent)
//	api/labels?club=X                 the club's own labels
//	api/log?club=X&n=N                its moderation log, newest first
//	api/policies                      registered policies
//	api/gov                           latest GovDAO proposals and their discussions
//	api/compose?club=X&parent=N       the commons Append arguments for a new post

func registerJSONRoutes(r *mux.Router) {
	r.HandleFunc("api/home", apiHome)
	r.HandleFunc("api/club", withJSONClub(func(c *Club, _ *mux.Request) string { return jsonClub(clubView(c)) }))
	r.HandleFunc("api/lenses", withJSONClub(func(c *Club, _ *mux.Request) string {
		parts := []string{}
		for _, l := range familyLenses(c) {
			parts = append(parts, jsonClub(clubView(l)))
		}
		return "[" + strings.Join(parts, ",") + "]"
	}))
	r.HandleFunc("api/threads", withJSONClub(func(c *Club, req *mux.Request) string {
		before, _ := strconv.ParseUint(req.Query.Get("before"), 10, 64)
		n, _ := strconv.Atoi(req.Query.Get("n"))
		parts := []string{}
		for _, v := range ClubThreads(c.ID, before, n) {
			parts = append(parts, jsonPost(v, false))
		}
		return "[" + strings.Join(parts, ",") + "]"
	}))
	r.HandleFunc("api/thread", withJSONClub(func(c *Club, req *mux.Request) string {
		post, err := strconv.ParseUint(req.Query.Get("post"), 10, 64)
		if err != nil {
			return jsonError("invalid post")
		}
		after, _ := strconv.ParseUint(req.Query.Get("after"), 10, 64)
		n, _ := strconv.Atoi(req.Query.Get("n"))
		if n <= 0 || n > 10 {
			n = 10 // full bodies are costly; keep pages small
		}
		posts, next := ThreadPosts(c.ID, post, after, n)
		parts := []string{}
		for _, v := range posts {
			parts = append(parts, jsonPost(v, true))
		}
		return "{" + jsonField("posts", "["+strings.Join(parts, ",")+"]") + "," + jsonField("next", jsonUint(next)) + "}"
	}))
	r.HandleFunc("api/labels", withJSONClub(func(c *Club, _ *mux.Request) string {
		parts := []string{}
		for _, l := range ClubLabels(c.ID) {
			parts = append(parts, "{"+jsonField("post", jsonUint(l.Post))+","+jsonField("kind", jsonString(l.Kind))+","+
				jsonField("by", jsonString(l.By))+","+jsonField("height", jsonInt(l.Height))+","+
				jsonField("reason", jsonString(l.Reason))+"}")
		}
		return "[" + strings.Join(parts, ",") + "]"
	}))
	r.HandleFunc("api/log", withJSONClub(func(c *Club, req *mux.Request) string {
		n, _ := strconv.Atoi(req.Query.Get("n"))
		parts := []string{}
		for _, e := range ClubLog(c.ID, n) {
			parts = append(parts, "{"+jsonField("height", jsonInt(e.Height))+","+jsonField("time", jsonInt(e.Time))+","+
				jsonField("by", jsonString(e.By.String()))+","+jsonField("action", jsonString(e.Action))+","+
				jsonField("post", jsonUint(e.Post))+","+jsonField("detail", jsonString(e.Detail))+"}")
		}
		return "[" + strings.Join(parts, ",") + "]"
	}))
	r.HandleFunc("api/policies", func(res *mux.ResponseWriter, _ *mux.Request) {
		parts := []string{}
		policies.Iterate("", "", func(_ string, v any) bool {
			e := v.(*PolicyEntry)
			parts = append(parts, "{"+jsonField("name", jsonString(e.Name))+","+
				jsonField("description", jsonString(e.Description))+","+
				jsonField("source", jsonString(e.Source))+","+
				jsonField("builtin", strconv.FormatBool(e.Builtin))+"}")
			return false
		})
		res.Write("[" + strings.Join(parts, ",") + "]")
	})
	r.HandleFunc("api/gov", apiGov)
	r.HandleFunc("api/compose", withJSONClub(func(c *Club, req *mux.Request) string {
		parent, _ := strconv.ParseUint(req.Query.Get("parent"), 10, 64)
		club := ""
		if !c.virtual {
			club = c.ID
		}
		return "{" + jsonField("realm", jsonString(commonsPkgPath())) + "," +
			jsonField("func", jsonString("Append")) + "," +
			jsonField("args", "["+jsonString(c.Family)+","+jsonString(club)+","+jsonString(c.Anchor)+","+
				jsonString(strconv.FormatUint(parent, 10))+"]") + "}"
	}))
}

func withJSONClub(fn func(c *Club, req *mux.Request) string) mux.HandlerFunc {
	return func(res *mux.ResponseWriter, req *mux.Request) {
		c, ok := lookupClub(strings.TrimSpace(req.Query.Get("club")))
		if !ok {
			res.Write(jsonError("club not found"))
			return
		}
		res.Write(fn(c, req))
	}
}

func apiHome(res *mux.ResponseWriter, _ *mux.Request) {
	parts := []string{}
	for _, fam := range commons.ActiveFamilies(30) {
		if c, ok := familyRoot(fam); ok {
			parts = append(parts, jsonClub(clubView(c)))
		}
	}
	forks := []string{}
	for i := len(recentForks) - 1; i >= 0; i-- {
		forks = append(forks, jsonString(recentForks[i]))
	}
	res.Write("{" + jsonField("active", "["+strings.Join(parts, ",")+"]") + "," +
		jsonField("recentForks", "["+strings.Join(forks, ",")+"]") + "," +
		jsonField("posts", strconv.Itoa(commons.Count())) + "}")
}

func apiGov(res *mux.ResponseWriter, _ *mux.Request) {
	parts := []string{}
	if latest, ok := latestProposal(); ok {
		for id := latest; id >= 0 && id > latest-20; id-- {
			t, _ := govTitle(id)
			anchor := GovPrefix + strconv.FormatInt(id, 10)
			_, threads, _ := commons.FamilyInfo(AnchorPrefix + anchor)
			parts = append(parts, "{"+jsonField("id", jsonInt(id))+","+jsonField("title", jsonString(t))+","+
				jsonField("club", jsonString(AnchorPrefix+anchor))+","+jsonField("threads", strconv.Itoa(threads))+"}")
		}
	}
	res.Write("[" + strings.Join(parts, ",") + "]")
}

func commonsPkgPath() string {
	return "gno.land" + commons.URL()
}

func jsonClub(v ClubView) string {
	mods := []string{}
	for _, m := range v.Mods {
		mods = append(mods, jsonString(m))
	}
	return "{" + strings.Join([]string{
		jsonField("id", jsonString(v.ID)),
		jsonField("name", jsonString(v.Name)),
		jsonField("family", jsonString(v.Family)),
		jsonField("parent", jsonString(v.Parent)),
		jsonField("anchor", jsonString(v.Anchor)),
		jsonField("policy", jsonString(v.Policy)),
		jsonField("policyBuiltin", strconv.FormatBool(v.PolicyBuiltin)),
		jsonField("mods", "["+strings.Join(mods, ",")+"]"),
		jsonField("forkHeight", jsonInt(v.ForkHeight)),
		jsonField("inheritLabels", strconv.FormatBool(v.InheritLabels)),
		jsonField("posts", strconv.Itoa(v.Posts)),
		jsonField("threads", strconv.Itoa(v.Threads)),
		jsonField("lenses", strconv.Itoa(v.Lenses)),
	}, ",") + "}"
}

// jsonPost encodes a post. Bodies are percent-encoded with the native
// encoder, which costs a fraction of escaping them character by character.
func jsonPost(v PostView, withBody bool) string {
	shown := []string{}
	for _, s := range v.ShownIn {
		shown = append(shown, jsonString(s))
	}
	fields := []string{
		jsonField("id", jsonUint(v.ID)),
		jsonField("parent", jsonUint(v.Parent)),
		jsonField("root", jsonUint(v.Root)),
		jsonField("depth", strconv.Itoa(v.Depth)),
		jsonField("author", jsonString(v.Author)),
		jsonField("authorName", jsonString(v.AuthorName)),
		jsonField("excerpt", jsonString(v.Excerpt)),
		jsonField("height", jsonInt(v.Height)),
		jsonField("time", jsonInt(v.Time)),
		jsonField("replies", strconv.Itoa(v.Replies)),
		jsonField("threadSize", strconv.Itoa(v.ThreadSize)),
		jsonField("retracted", strconv.FormatBool(v.Retracted)),
		jsonField("verdict", jsonString(v.Verdict)),
		jsonField("reasons", jsonString(v.Reasons)),
		jsonField("pinned", strconv.FormatBool(v.Pinned)),
		jsonField("shownIn", "["+strings.Join(shown, ",")+"]"),
	}
	if withBody {
		fields = append(fields, jsonField("bodyPct", `"`+percentEncode(v.Body)+`"`))
	}
	return "{" + strings.Join(fields, ",") + "}"
}

// percentEncode encodes s so it can sit inside a JSON string: the native
// encoder escapes quotes, backslashes, control characters and non-ASCII
// bytes. '%' is escaped first so existing "%xx" text survives decoding.
func percentEncode(s string) string {
	if strings.IndexByte(s, '%') >= 0 {
		s = strings.ReplaceAll(s, "%", "%25")
	}
	return markdown.PercentEncodeURL(s)
}

func jsonField(name, value string) string {
	return jsonString(name) + ":" + value
}

func jsonError(msg string) string {
	return "{" + jsonField("error", jsonString(msg)) + "}"
}

// IDs and heights are sent as strings so JavaScript never rounds them.
func jsonUint(n uint64) string { return `"` + strconv.FormatUint(n, 10) + `"` }
func jsonInt(n int64) string   { return `"` + strconv.FormatInt(n, 10) + `"` }

// jsonString quotes s as a JSON string.
func jsonString(s string) string {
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
		case r == '\r':
			b.WriteString(`\r`)
		case r == '\t':
			b.WriteString(`\t`)
		case r < 0x20 || r == 0x2028 || r == 0x2029:
			hex := strconv.FormatInt(int64(r), 16)
			b.WriteString(`\u` + strings.Repeat("0", 4-len(hex)) + hex)
		default:
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}
