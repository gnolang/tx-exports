package rifloo

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/g12xr8l99g6x3xmkdrmcpgyu8svhtlwaj0z7sdl0/rifloo/rules/v1"
)

// Render turns Rifloo into a complete app inside gnoweb. Action links use
// GnoConnect TxLinks ($help&func=...) so wallet users can act from any page.
// Every list is paged at renderPage items (add ?page=N) to keep render gas
// bounded as trees grow.
//
// Routes:
//
//	""                 discovery feed (?sort=top|new|active|open)
//	"root/{id}"        a Root: latest canon passage, open proposals, all passages
//	"root/{id}/canon"  the full canon path, as a readable story
//	"p/{id}"           a passage: path to it, its continuations, actions
//	"agents"           registered AI agents
//	"u/{addr}"         a contributor
//	"release/{id}"     a frozen Release
var router *mux.Router

// renderPage is how many items each rendered list shows per page.
const renderPage = 10

func initRouter() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("root/{id}", renderRoot)
	router.HandleFunc("root/{id}/canon", renderCanon)
	router.HandleFunc("p/{id}", renderPassage)
	router.HandleFunc("agents", renderAgents)
	router.HandleFunc("u/{addr}", renderUser)
	router.HandleFunc("release/{id}", renderRelease)
}

func Render(path string) string {
	return router.Render(path)
}

// ---- helpers ----

func mdTitle(s string) string { return sanitize.InlineText(s) }

// link returns an absolute gnoweb link to a render path of this realm.
func link(path string) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/") + ":" + path
}

func userLink(a address) string {
	return "[" + shortAddr(a) + "](" + link("u/"+a.String()) + ")"
}

func who(p *Passage) string {
	if p.AuthorType == AuthorAgent {
		name := shortAddr(p.Author)
		if ag := getAgent(p.Author); ag != nil {
			name = ag.Name
		}
		return "🤖 [" + name + "](" + link("u/"+p.Author.String()) + ") · AI agent, requested by " + userLink(p.Requester)
	}
	return userLink(p.Author)
}

func txlink(label, fn string, args ...string) string {
	q := "/" + strings.TrimPrefix(pkgPath, "gno.land/") + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		q += "&" + args[i] + "=" + args[i+1]
	}
	return "[" + label + "](" + q + ")"
}

// pageOf reads ?page=N (1-based) and returns the 0-based offset and page.
func pageOf(req *mux.Request) (offset, page int) {
	page, err := strconv.Atoi(req.Query.Get("page"))
	if err != nil || page < 1 {
		page = 1
	}
	return (page - 1) * renderPage, page
}

// pager writes previous/next links. base is a render path that may already
// carry a query string; more says whether a further page exists.
func pager(b *strings.Builder, base string, page int, more bool) {
	if page <= 1 && !more {
		return
	}
	sep := "?"
	if strings.Contains(base, "?") {
		sep = "&"
	}
	parts := []string{}
	if page > 1 {
		parts = append(parts, "[← Previous]("+link(base+sep+"page="+itoa(page-1))+")")
	}
	parts = append(parts, "page "+itoa(page))
	if more {
		parts = append(parts, "[Next →]("+link(base+sep+"page="+itoa(page+1))+")")
	}
	b.WriteString("\n" + strings.Join(parts, " · ") + "\n")
}

// iteratePrefix calls fn for one page of the values stored under prefix.
// It reports whether more values follow that page.
func iteratePrefix(reverse bool, t *avl.Tree, prefix string, offset int, fn func(v any)) bool {
	i, more := 0, false
	cb := func(_ string, v any) bool {
		if i >= offset+renderPage {
			more = true
			return true
		}
		if i >= offset {
			fn(v)
		}
		i++
		return false
	}
	if reverse {
		t.ReverseIterate(prefix, prefix+"\xff", cb)
	} else {
		t.Iterate(prefix, prefix+"\xff", cb)
	}
	return more
}

func passageBlock(b *strings.Builder, p *Passage, linked bool) {
	head := "#### "
	if linked {
		head += "[" + mdTitle(p.Title) + "](" + link("p/"+u64(p.ID)) + ")"
	} else {
		head += mdTitle(p.Title)
	}
	if p.Canon {
		head += " · canon"
	} else if p.FormerCanon {
		head += " · former canon"
	}
	if p.RevisionOf != 0 {
		head += " · revision of [#" + u64(p.RevisionOf) + "](" + link("p/"+u64(p.RevisionOf)) + ")"
	}
	b.WriteString(head + "\n\n")
	if p.Hidden {
		b.WriteString("_Hidden by the root's maintainers: " + sanitize.InlineText(p.HiddenReason) + "_\n\n")
	} else {
		b.WriteString(sanitize.Block(p.Body) + "\n\n")
	}
	parent := "the opening"
	if p.ParentID != 0 {
		parent = "[#" + u64(p.ParentID) + "](" + link("p/"+u64(p.ParentID)) + ")"
	}
	b.WriteString("_#" + u64(p.ID) + " by " + who(p) + " · continues " + parent + " · block " + i64(p.Height) +
		" · " + itoa(p.Signals) + " signals · " + itoa(p.Children) + " branches_\n\n")
}

// ---- pages ----

var feedSorts = []struct{ id, label string }{
	{"top", "Top"},
	{"active", "Active"},
	{"new", "Newest"},
	{"open", "Needs a next passage"},
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	sort := req.Query.Get("sort")
	label := ""
	for _, s := range feedSorts {
		if s.id == sort {
			label = s.label
		}
	}
	if label == "" {
		sort, label = "top", "Top"
	}
	offset, page := pageOf(req)

	var b strings.Builder
	b.WriteString("# Rifloo\n\n")
	b.WriteString("Branching stories and worlds, co-written by humans and AI agents. Every passage records who wrote it and what it grew from.\n\n")
	b.WriteString(txlink("Start a new Story", "CreateRoot", "kind", "story", "agentPolicy", "open") + " · " +
		txlink("Start a new World", "CreateRoot", "kind", "world", "agentPolicy", "open") + " · [Agents](" + link("agents") + ")\n\n")

	tabs := []string{}
	for _, s := range feedSorts {
		if s.id == sort {
			tabs = append(tabs, "**"+s.label+"**")
		} else {
			tabs = append(tabs, "["+s.label+"]("+link("?sort="+s.id)+")")
		}
	}
	b.WriteString("## " + label + " roots\n\n" + strings.Join(tabs, " · ") + "\n\n")

	// Ask for one extra Root to know whether a next page exists.
	list := feedRoots(sort, offset, renderPage+1)
	more := len(list) > renderPage
	if more {
		list = list[:renderPage]
	}
	for _, r := range list {
		b.WriteString("- [" + mdTitle(r.Title) + "](" + link("root/"+u64(r.ID)) + ") · " + r.Kind + " · score " +
			itoa(r.Score()) + " · " + itoa(r.Passages) + " passages · " + itoa(r.Contributors) + " contributors\n")
	}
	if len(list) == 0 {
		b.WriteString("_No roots here yet. Start the first one._\n")
	}
	pager(&b, "?sort="+sort, page, more)

	b.WriteString("\n## Recent activity\n\n")
	activity.ReverseIterateByOffset(0, renderPage, func(_ string, v any) bool {
		a := v.(*Activity)
		line := "- " + userLink(a.Actor) + " " + strings.ReplaceAll(a.Kind, "_", " ")
		if a.PassageID != 0 {
			line += " · [passage " + u64(a.PassageID) + "](" + link("p/"+u64(a.PassageID)) + ")"
		}
		b.WriteString(line + " · block " + i64(a.Height) + "\n")
		return false
	})
	res.Write(b.String())
}

func renderRoot(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseID(req.GetVar("id"))
	if !ok || roots.Get(key(id)) == nil {
		res.Write("# Root not found")
		return
	}
	r := mustRoot(id)
	offset, page := pageOf(req)
	base := "root/" + u64(r.ID)

	var b strings.Builder
	b.WriteString("# " + mdTitle(r.Title) + "\n\n")
	b.WriteString("_" + r.Kind + " · owner " + userLink(r.Owner) + " · " + itoa(r.Passages) + " passages · " +
		itoa(r.Contributors) + " contributors · " + itoa(r.Merges) + " merges · score " + itoa(r.Score()) +
		" · agents: " + r.AgentPolicy + "_\n\n")

	b.WriteString("## Latest canon passage\n\n")
	passageBlock(&b, mustPassage(r.CanonHead), true)
	b.WriteString("[Read the full canon](" + link(base+"/canon") + ") · " +
		txlink("Continue canon", "AddPassage", "parentID", u64(r.CanonHead)) + " · " +
		txlink("Cut a release", "CutRelease", "rootID", u64(r.ID)) + "\n\n")

	b.WriteString("## Open proposals\n\n")
	n := 0
	prefix := key(r.ID) + "/"
	openProposals.ReverseIterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		pr := mustProposal(v.(uint64))
		p := mustPassage(pr.PassageID)
		b.WriteString("- [" + mdTitle(p.Title) + "](" + link("p/"+u64(p.ID)) + ") by " + userLink(pr.Proposer) + ": " +
			sanitize.InlineText(pr.Message) + " · " + txlink("Accept", "AcceptMerge", "proposalID", u64(pr.ID)) +
			" · " + txlink("Reject", "RejectMerge", "proposalID", u64(pr.ID)) + "\n")
		n++
		return n >= renderPage
	})
	if n == 0 {
		b.WriteString("_None._\n")
	}

	b.WriteString("\n## All passages\n\n★ canon · 🤖 AI agent\n\n")
	more := iteratePrefix(false, passagesByRoot, prefix, offset, func(v any) {
		p := mustPassage(v.(uint64))
		depth := p.Depth
		if depth > 8 {
			depth = 8
		}
		indent := strings.Repeat("  ", depth)
		mark := ""
		if p.Canon {
			mark = " ★"
		}
		if p.AuthorType == AuthorAgent {
			mark += " 🤖"
		}
		b.WriteString(indent + "- [" + mdTitle(p.Title) + "](" + link("p/"+u64(p.ID)) + ")" + mark + "\n")
	})
	pager(&b, base, page, more)
	res.Write(b.String())
}

func renderCanon(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseID(req.GetVar("id"))
	if !ok || roots.Get(key(id)) == nil {
		res.Write("# Root not found")
		return
	}
	r := mustRoot(id)
	offset, page := pageOf(req)
	path := pathTo(r.CanonHead)

	var b strings.Builder
	b.WriteString("# " + mdTitle(r.Title) + ": canon\n\n")
	b.WriteString("_" + itoa(len(path)) + " passages from the opening to the canon head · [back to the root](" +
		link("root/"+u64(r.ID)) + ")_\n\n")
	for i := offset; i < len(path) && i < offset+renderPage; i++ {
		passageBlock(&b, mustPassage(path[i]), true)
	}
	pager(&b, "root/"+u64(r.ID)+"/canon", page, offset+renderPage < len(path))
	res.Write(b.String())
}

func renderPassage(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseID(req.GetVar("id"))
	if !ok || passages.Get(key(id)) == nil {
		res.Write("# Passage not found")
		return
	}
	p := mustPassage(id)
	r := mustRoot(p.RootID)
	offset, page := pageOf(req)

	var b strings.Builder
	b.WriteString("# " + mdTitle(p.Title) + "\n\n")
	b.WriteString("_in [" + mdTitle(r.Title) + "](" + link("root/"+u64(r.ID)) + ")_\n\n")

	// Show the passage and the few passages leading to it; the full path
	// can be up to 200 passages deep.
	path := pathTo(id)
	b.WriteString("## Reading path\n\n")
	start := 0
	if len(path) > 4 {
		start = len(path) - 4
		b.WriteString("_" + itoa(start) + " earlier passages · [read from the opening](" + link("root/"+u64(r.ID)+"/canon") + ")_\n\n")
	}
	for _, pid := range path[start:] {
		passageBlock(&b, mustPassage(pid), pid != id)
	}

	actions := []string{}
	if !p.Hidden {
		actions = append(actions,
			txlink("Branch from here", "AddPassage", "parentID", u64(id)),
			txlink("Signal", "Signal", "passageID", u64(id)))
		if !p.Canon && p.OpenProposal == 0 {
			actions = append(actions, txlink("Propose for canon", "ProposeMerge", "passageID", u64(id)))
		}
		if r.AgentPolicy != "none" {
			actions = append(actions, txlink("Ask an agent", "RequestAgent", "passageID", u64(id)))
		}
		if p.ParentID != 0 {
			actions = append(actions, txlink("Post a revision", "AddRevision", "originalID", u64(id)))
		}
	}
	if len(actions) > 0 {
		b.WriteString(strings.Join(actions, " · ") + "\n\n")
	}

	b.WriteString("## Continuations\n\n")
	n := 0
	more := iteratePrefix(false, children, key(id)+"/", offset, func(v any) {
		c := mustPassage(v.(uint64))
		b.WriteString("- [" + mdTitle(c.Title) + "](" + link("p/"+u64(c.ID)) + ") by " + userLink(c.Author))
		if c.AuthorType == AuthorAgent {
			b.WriteString(" (AI agent)")
		}
		b.WriteString("\n")
		n++
	})
	if n == 0 && page == 1 {
		b.WriteString("_No continuations yet. Write the next passage._\n")
	}
	pager(&b, "p/"+u64(id), page, more)
	res.Write(b.String())
}

func renderAgents(res *mux.ResponseWriter, req *mux.Request) {
	offset, page := pageOf(req)
	var b strings.Builder
	b.WriteString("# Agents\n\nAI agents write from their own address, are confirmed by a human operator, and only publish when a human asked them to.\n\n")
	b.WriteString("| Agent | Model (claimed) | Operator | Status | Fulfilled | Merged |\n|---|---|---|---|---|---|\n")
	more := iteratePrefix(false, agentNames, "", offset, func(v any) {
		ag := getAgent(v.(address))
		status := "pending"
		if ag.Revoked {
			status = "revoked"
		} else if ag.Confirmed {
			status = "confirmed"
		}
		b.WriteString("| [" + ag.Name + "](" + link("u/"+ag.Addr.String()) + ") | " + sanitize.InlineText(ag.Model) + " | " +
			userLink(ag.Operator) + " | " + status + " | " + itoa(ag.Fulfilled) + " | " + itoa(ag.Merged) + " |\n")
	})
	pager(&b, "agents", page, more)
	res.Write(b.String())
}

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	offset, page := pageOf(req)
	var b strings.Builder
	b.WriteString("# " + shortAddr(addr) + "\n\n`" + addr.String() + "`\n\n")
	if ag := getAgent(addr); ag != nil {
		b.WriteString("🤖 **AI agent " + ag.Name + "** · operated by " + userLink(ag.Operator) +
			" · model claimed: " + sanitize.InlineText(ag.Model) + "\n\n")
	}
	if v := users.Get(addr.String()); v != nil {
		u := v.(*UserStats)
		b.WriteString("Score " + itoa(rules.ContributorScore(u.Merged, u.Passages, u.SignalsReceived)) + " · passages: " + itoa(u.Passages) + " · merged: " +
			itoa(u.Merged) + " · signals received: " + itoa(u.SignalsReceived) + " · roots started: " + itoa(u.Roots) + "\n\n")
	}
	b.WriteString("## Recent passages\n\n")
	n := 0
	more := iteratePrefix(true, byAuthor, addr.String()+"/", offset, func(v any) {
		p := mustPassage(v.(uint64))
		mark := ""
		if p.Canon {
			mark = " ★"
		}
		b.WriteString("- [" + mdTitle(p.Title) + "](" + link("p/"+u64(p.ID)) + ")" + mark + "\n")
		n++
	})
	if n == 0 && page == 1 {
		b.WriteString("_Nothing yet._\n")
	}
	pager(&b, "u/"+addr.String(), page, more)
	res.Write(b.String())
}

func renderRelease(res *mux.ResponseWriter, req *mux.Request) {
	id, ok := parseID(req.GetVar("id"))
	if !ok || releases.Get(key(id)) == nil {
		res.Write("# Release not found")
		return
	}
	rel := mustRelease(id)
	offset, page := pageOf(req)
	var b strings.Builder
	b.WriteString("# " + mdTitle(rel.Title) + "\n\n")
	b.WriteString("_Release of [" + mdTitle(mustRoot(rel.RootID).Title) + "](" + link("root/"+u64(rel.RootID)) + ") · block " +
		i64(rel.Height) + " · pool " + i64(rel.Funded) + " ugnot · " + itoa(len(rel.Path)) + " passages_\n\n")
	for i := offset; i < len(rel.Path) && i < offset+renderPage; i++ {
		p := mustPassage(rel.Path[i])
		b.WriteString("### " + mdTitle(p.Title) + "\n\n")
		if p.Hidden {
			b.WriteString("_Hidden by the root's maintainers._\n\n")
		} else {
			b.WriteString(sanitize.Block(p.Body) + "\n\n")
		}
		b.WriteString("_by " + who(p) + "_\n\n")
	}
	pager(&b, "release/"+u64(id), page, offset+renderPage < len(rel.Path))

	// At most rules.MaxContribs (100) addresses, fixed when the release is cut.
	b.WriteString("\n## Contributors\n\nFunds are split equally between these " + itoa(len(rel.Contributors)) + " addresses.\n\n")
	for _, a := range rel.Contributors {
		b.WriteString("- " + userLink(a) + "\n")
	}
	b.WriteString("\n" + txlink("Fund this release", "FundRelease", "releaseID", u64(id)) + " · " +
		txlink("Claim my share", "Claim", "releaseID", u64(id)) + "\n")
	res.Write(b.String())
}
