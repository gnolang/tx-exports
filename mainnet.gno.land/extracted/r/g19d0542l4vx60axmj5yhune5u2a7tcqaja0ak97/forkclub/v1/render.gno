package forkclub

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
)

// GovPrefix is the anchor prefix of GovDAO proposal discussions.
const GovPrefix = "gno.land/r/gov/dao:"

const threadsPerPage = 20

// selfPkgPath is this realm's package path; selfURL is its gnoweb path,
// e.g. "/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/v1".
var selfPkgPath, selfURL string

func init() {
	selfPkgPath = unsafe.CurrentRealm().PkgPath()
	selfURL = strings.TrimPrefix(selfPkgPath, runtime.ChainDomain())
}

// newRouter builds the page router. It is built per call rather than stored,
// because a stored router (its routes and closures) is realm state that
// costs storage deposit.
func newRouter() *mux.Router {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("new", renderNew)
	r.HandleFunc("policies", renderPolicies)
	r.HandleFunc("gov", renderGov)
	r.HandleFunc("gov/open", renderGovOpen)
	r.HandleFunc("u/{addr}", renderAuthor)
	r.HandleFunc("c/{club}", withClub(renderClub))
	r.HandleFunc("c/{club}/t/{post}", withClub(renderThread))
	r.HandleFunc("c/{club}/hidden", withClub(renderHidden))
	r.HandleFunc("c/{club}/log", withClub(renderLog))
	r.HandleFunc("c/{club}/fork", withClub(renderFork))
	r.HandleFunc("c/{club}/mod/{post}", withClub(renderMod))
	r.HandleFunc("c/{club}/tree", withClub(renderTree))
	r.HandleFunc("a", withAnchor(renderClub))
	r.HandleFunc("a/t/{post}", withAnchor(renderThread))
	r.HandleFunc("a/fork", withAnchor(renderFork))
	r.HandleFunc("a/tree", withAnchor(renderTree))
	registerJSONRoutes(r)
	return r
}

// Render serves every Fork Club page. The lens always sits in the URL,
// because Render cannot see who is viewing; that also makes views shareable.
func Render(path string) string {
	return newRouter().Render(path)
}

type clubHandler func(res *mux.ResponseWriter, req *mux.Request, c *Club)

func withClub(fn clubHandler) mux.HandlerFunc {
	return func(res *mux.ResponseWriter, req *mux.Request) {
		v := clubs.Get(req.GetVar("club"))
		if v == nil {
			res.Write(h1("Club not found") + link("← All clubs", selfURL) + "\n")
			return
		}
		fn(res, req, v.(*Club))
	}
}

func withAnchor(fn clubHandler) mux.HandlerFunc {
	return func(res *mux.ResponseWriter, req *mux.Request) {
		anchor := req.Query.Get("anchor")
		if !validAnchor(anchor) {
			res.Write(h1("No discussion selected") + "Add `?anchor=` with a path or ID to open its discussion. " +
				"Anchors use letters, digits and `" + "-_.~/:@!$+,;=*#?&%" + "`, up to 256 bytes.\n")
			return
		}
		fn(res, req, anchorRoot(anchor))
	}
}

// --- pages ---

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(h1("Fork Club"))
	res.Write("Communities where anyone can fork the moderators without losing the conversation.\n\n")
	res.Write("Posts live in the " + link("commons", commons.URL()) + " and are never deleted. " +
		"A club is a lens over them: moderators, labels and a policy written in readable Go. " +
		"Fork a club in one transaction and you keep every post; only the rules change.\n\n")
	res.Write(link("Start a club", selfURL+":new") + " · " + link("Policies", selfURL+":policies") +
		" · " + link("GovDAO proposal discussions", selfURL+":gov") + "\n\n")

	res.Write(h2("Active discussions"))
	fams := commons.ActiveFamilies(30)
	if len(fams) == 0 {
		res.Write("Nothing yet. Start a club, or open the discussion of any path with " +
			md.InlineCode(selfURL+":a?anchor=<path>") + ".\n\n")
	}
	for _, fam := range fams {
		c, ok := familyRoot(fam)
		if !ok {
			continue
		}
		_, threads, last := commons.FamilyInfo(fam)
		res.Write("- " + link(displayName(c), clubURL(c)) + " · " + plural(threads, "thread", "threads") + " · " +
			lensCount(c) + " · last post at block " + strconv.FormatInt(last, 10) + "\n")
	}

	res.Write("\n" + h2("Recent forks"))
	n := 0
	for i := len(recentForks) - 1; i >= 0; i-- {
		c, ok := lookupClub(recentForks[i])
		if !ok {
			continue
		}
		parent, ok := lookupClub(c.Parent)
		if !ok {
			continue
		}
		res.Write("- " + link(c.Name, clubURL(c)) + " forked from " + link(displayName(parent), clubURL(parent)) +
			" by " + authorLink(c.Creator) + " at block " + strconv.FormatInt(c.Created, 10) + "\n")
		n++
	}
	if n == 0 {
		res.Write("No forks yet.\n")
	}
}

func renderNew(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(h1("Start a club"))
	res.Write(link("← Fork Club", selfURL) + "\n\n")
	res.Write("A new club starts its own conversation, and you become its first moderator. " +
		"To moderate an existing conversation differently, fork its club instead.\n\n")
	form := mdform.New("exec", "NewClub")
	form.Input("id", "placeholder", "short-id", "required", "true",
		"description", "3-32 lowercase letters, digits or hyphens; it becomes the club's URL")
	form.Input("name", "placeholder", "Display name")
	form.Input("policyName", "value", DefaultPolicy, "description", "A policy from the policies page")
	res.Write(form.String() + "\n")
}

func renderClub(res *mux.ResponseWriter, req *mux.Request, c *Club) {
	var before uint64
	if raw := req.Query.Get("before"); raw != "" {
		before, _ = strconv.ParseUint(raw, 10, 64)
	}

	res.Write(h1(displayName(c)))
	if id, ok := govID(c.Anchor); ok && c.virtual {
		if t, ok := govTitle(id); ok {
			res.Write(md.Bold(sanitize.InlineText(t)) + "\n\n")
		}
	}
	res.Write(link("← Fork Club", selfURL))
	if c.virtual {
		if u := anchorPageURL(c.Anchor); u != "" {
			res.Write(" · " + link("Open what this is about", u))
		}
		res.Write("\n\n> [!NOTE]\n> This is the open root lens: no moderators, the open policy. " +
			"Fork it to moderate your own view; every post stays visible here.\n\n")
	} else {
		if c.Parent != "" {
			if parent, ok := lookupClub(c.Parent); ok {
				res.Write(" · forked from " + link(displayName(parent), clubURL(parent)) +
					" at block " + strconv.FormatInt(c.ForkHeight, 10))
				if c.InheritLabels {
					res.Write(", inheriting its labels")
				}
			}
		}
		res.Write("\n\n")
	}
	res.Write(lensLine(c) + "\n\n")

	actions := []string{
		link("New thread", composeURL(c, 0, clubURL(c))),
		link("Fork this lens", forkURL(c)),
		link("Fork tree", treeURL(c)),
	}
	if !c.virtual {
		actions = append(actions, link("What this lens hides", selfURL+":c/"+c.ID+"/hidden"),
			link("Moderation log", selfURL+":c/"+c.ID+"/log"))
	}
	res.Write(strings.Join(actions, " · ") + "\n\n")

	res.Write(h2("Threads"))
	shown, hidden, next := threadPage(c, before, threadsPerPage)
	if len(shown) == 0 && hidden == 0 {
		res.Write("No threads yet. " + link("Start the first one", composeURL(c, 0, clubURL(c))) + ".\n")
		return
	}
	for _, j := range shown {
		line := "- "
		if j.Pinned {
			line += "**Pinned** · "
		}
		line += link(title(j.Post), threadURL(c, j.Post.ID)) + " · " + authorLink(j.Post.Author) +
			" · " + plural(j.Post.ThreadSize, "reply", "replies") + " · block " + strconv.FormatInt(j.Post.Height, 10)
		if j.Verdict == policy.Collapse {
			line += " · *folded: " + sanitize.InlineText(reasons(j)) + "*"
		}
		res.Write(line + "\n")
	}
	if hidden > 0 {
		res.Write("\nThis lens hid " + plural(hidden, "thread", "threads") + " on this page.")
		if !c.virtual {
			res.Write(" " + link("See what it hides", selfURL+":c/"+c.ID+"/hidden") + ".")
		}
		res.Write("\n")
	}
	if next != 0 {
		res.Write("\n" + link("Older threads", withQuery(clubURL(c), "before", strconv.FormatUint(next, 10))) + "\n")
	}
}

func renderThread(res *mux.ResponseWriter, req *mux.Request, c *Club) {
	rootID, err := strconv.ParseUint(req.GetVar("post"), 10, 64)
	if err != nil {
		res.Write("Invalid post ID.\n")
		return
	}
	after, _ := strconv.ParseUint(req.Query.Get("after"), 10, 64)
	root, ok := commons.Get(rootID)
	if !ok || root.Family != c.Family || root.Parent != 0 {
		res.Write(h1("Thread not found") + link("← Back", clubURL(c)) + "\n")
		return
	}

	height := runtime.ChainHeight()
	res.Write(h1(title(root)))
	res.Write(link("← "+displayName(c), clubURL(c)) + " · " + lensLine(c) + "\n\n")

	posts := []commons.Post{}
	n := MaxThreadPage
	if after == 0 {
		posts = append(posts, root)
		n--
	} else {
		res.Write(link("← From the start", threadURL(c, rootID)) + "\n\n")
	}
	replies, next := commons.ThreadPage(rootID, after, n)
	posts = append(posts, replies...)

	others := otherLenses(c)
	for _, p := range posts {
		j := judge(c, p, height)
		res.Write(postBlock(c, j, shownIn(others, p, j, height)))
	}
	if next != 0 {
		res.Write("\n" + link("Newer replies →", withQuery(threadURL(c, rootID), "after", strconv.FormatUint(next, 10))) + "\n")
	}
	res.Write("\n" + link("Reply to the thread", composeURL(c, rootID, threadURL(c, rootID))) + "\n")
}

func renderHidden(res *mux.ResponseWriter, _ *mux.Request, c *Club) {
	res.Write(h1("What " + c.Name + " hides"))
	res.Write(link("← "+c.Name, clubURL(c)) + "\n\n")
	res.Write("Nothing is ever deleted. These posts are still in the commons and visible in any lens whose rules allow them. " +
		ufmt.Sprintf("This page checks up to %d posts, newest threads first.\n\n", scanCap))
	list := hiddenPosts(c, 50)
	if len(list) == 0 {
		res.Write("This lens hides nothing right now.\n")
		return
	}
	others := otherLenses(c)
	height := runtime.ChainHeight()
	for _, j := range list {
		line := "- " + link("#"+strconv.FormatUint(j.Post.ID, 10), commons.PostURL(j.Post.ID)) +
			" by " + authorLink(j.Post.Author) + " · " + sanitize.InlineText(reasons(j)) +
			" · " + sanitize.InlineText(excerpt(j.Post.Body, 100))
		if shown := shownIn(others, j.Post, j, height); len(shown) > 0 {
			line += " · shown in " + lensLinks(shown, j.Post.Root)
		}
		res.Write(line + "\n")
	}
}

func renderLog(res *mux.ResponseWriter, _ *mux.Request, c *Club) {
	res.Write(h1("Moderation log: " + c.Name))
	res.Write(link("← "+c.Name, clubURL(c)) + "\n\n")
	res.Write("Every moderator action in this club, newest first.\n\n")
	for _, e := range ClubLog(c.ID, 100) {
		line := "- Block " + strconv.FormatInt(e.Height, 10) + " · " + authorLink(e.By) + " · " + md.InlineCode(e.Action)
		if e.Post != 0 {
			line += " · " + link("#"+strconv.FormatUint(e.Post, 10), commons.PostURL(e.Post))
		}
		if e.Detail != "" {
			line += " · " + sanitize.InlineText(e.Detail)
		}
		res.Write(line + "\n")
	}
}

func renderFork(res *mux.ResponseWriter, _ *mux.Request, c *Club) {
	res.Write(h1("Fork " + displayName(c)))
	res.Write(link("← "+displayName(c), clubURL(c)) + "\n\n")
	res.Write("Your fork sees every post in this conversation, past and future, and posts written in it reach the other lenses too. " +
		"It starts with this lens's policy and parameters, and you become its only moderator.\n\n")
	form := mdform.New("exec", "Fork")
	form.Input("parentID", "value", c.ID, "readonly", "true")
	form.Input("id", "placeholder", "my-fork", "required", "true",
		"description", "3-32 lowercase letters, digits or hyphens")
	form.Input("name", "placeholder", "Display name")
	if c.virtual {
		form.Radio("inheritLabels", "false", "checked", "true", "description", "An open root lens has no labels to inherit")
	} else {
		form.Radio("inheritLabels", "true", "description", "Keep the labels this club has applied so far")
		form.Radio("inheritLabels", "false", "checked", "true", "description", "Start with no labels")
	}
	res.Write(form.String() + "\n")
}

func renderMod(res *mux.ResponseWriter, req *mux.Request, c *Club) {
	postID, err := strconv.ParseUint(req.GetVar("post"), 10, 64)
	if err != nil {
		res.Write("Invalid post ID.\n")
		return
	}
	p, ok := commons.Get(postID)
	if !ok || p.Family != c.Family {
		res.Write(h1("Post not found in this conversation") + link("← "+c.Name, clubURL(c)) + "\n")
		return
	}
	j := judge(c, p, runtime.ChainHeight())
	res.Write(h1("Moderate post #" + strconv.FormatUint(postID, 10)))
	res.Write(link("← "+c.Name, clubURL(c)) + "\n\n")
	res.Write("Only moderators of this club can submit these. Labels apply in this club only, and every change is logged.\n\n")
	res.Write("By " + authorLink(p.Author) + ", currently " + md.Bold(j.Verdict.String()) + " here:\n")
	res.Write(sanitize.Blockquote(excerpt(p.Body, 280)) + "\n")

	own := c.labelsOn(postID)
	if len(own) > 0 {
		res.Write(h2("Labels in this club"))
		for _, l := range own {
			remove := txlink.Realm(selfPkgPath).NewLink("Unlabel").
				AddArgs("clubID", c.ID, "postID", strconv.FormatUint(postID, 10), "kind", l.Kind).URL()
			res.Write("- " + md.InlineCode(l.Kind) + " · " + sanitize.InlineText(orDash(l.Reason)) + " · " + link("Remove", remove) + "\n")
		}
		res.Write("\n")
	}

	res.Write(h2("Add a label"))
	form := mdform.New("exec", "Label")
	form.Input("clubID", "value", c.ID, "readonly", "true")
	form.Input("postID", "type", mdform.InputTypeNumber, "value", strconv.FormatUint(postID, 10), "readonly", "true")
	for i, k := range policy.LabelKinds() {
		if i == 0 {
			form.Radio("kind", k, "checked", "true")
		} else {
			form.Radio("kind", k)
		}
	}
	form.Input("reason", "placeholder", "Why (shown publicly, max 140 bytes)")
	res.Write(form.String() + "\n")
}

func renderTree(res *mux.ResponseWriter, _ *mux.Request, c *Club) {
	res.Write(h1("Fork tree"))
	res.Write(link("← "+displayName(c), clubURL(c)) + "\n\n")
	res.Write("Every lens on this conversation. They all see the same posts, each through its own rules.\n\n")
	res.Write("![Fork tree of this conversation](" + forkTreeSVG(c) + ")\n\n")
	lenses := familyLenses(c)
	depth := map[string]int{}
	for _, l := range lenses {
		d := 0
		if pd, ok := depth[l.Parent]; ok && l.Parent != "" {
			d = pd + 1
		}
		depth[l.ID] = d
		name := link(displayName(l), clubURL(l))
		if l.ID == c.ID {
			name = "**" + name + "** (you are here)"
		}
		res.Write(strings.Repeat("  ", d) + "- " + name + " · policy " + md.InlineCode(l.Policy) + "\n")
	}
	if len(lenses) >= maxLenses {
		res.Write(ufmt.Sprintf("\nShowing the first %d lenses.\n", maxLenses))
	}
}

func renderPolicies(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(h1("Policies"))
	res.Write(link("← Fork Club", selfURL) + "\n\n")
	res.Write("A policy is a pure Go function that decides what a lens shows. Read the source before you adopt one. " +
		"Built-in policies ship with Fork Club. Custom ones are registered by anyone: their source is the registrant's claim, " +
		"so they are marked unverified, and they only ever run for clubs that choose them.\n\n")
	res.Write("| Policy | What it does | Source | Registered by |\n| --- | --- | --- | --- |\n")
	policies.Iterate("", "", func(_ string, v any) bool {
		e := v.(*PolicyEntry)
		by := "built in"
		name := md.InlineCode(e.Name)
		if !e.Builtin {
			name += " (unverified)"
			by = authorLink(e.Registrar)
			if e.RegistrarPk != "" {
				by = link(e.RegistrarPk, "/"+strings.TrimPrefix(e.RegistrarPk, "gno.land/"))
			}
		}
		res.Write("| " + name + " | " + sanitize.TableCell(e.Description) + " | " +
			link(e.Source, sourceURL(e.Source)) + " | " + by + " |\n")
		return false
	})
	res.Write("\nTo add one, deploy the function in a `/p/` package, then call `RegisterPolicy` from a small realm. " +
		"See `gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/examples/nolinks` for a worked example.\n")
}

func renderGov(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(h1("GovDAO proposal discussions"))
	res.Write(link("← Fork Club", selfURL) + "\n\n")
	res.Write("Every GovDAO proposal can have a permanent discussion here, tied to its path.\n\n")
	form := mdform.New("path", "gov/open")
	form.Input("id", "type", mdform.InputTypeNumber, "placeholder", "Proposal number", "required", "true")
	res.Write(form.String() + "\n\n")

	if latest, ok := latestProposal(); ok {
		res.Write(h2("Latest proposals"))
		for id := latest; id >= 0 && id > latest-10; id-- {
			t, _ := govTitle(id)
			anchor := GovPrefix + strconv.FormatInt(id, 10)
			_, threads, _ := commons.FamilyInfo(AnchorPrefix + anchor)
			discuss := "start the discussion"
			if threads > 0 {
				discuss = plural(threads, "thread", "threads")
			}
			res.Write("- " + link("#"+strconv.FormatInt(id, 10)+" "+t, anchorURL(anchor)) + " · " + discuss + "\n")
		}
		res.Write("\n")
	} else {
		res.Write("GovDAO is not available on this chain.\n\n")
	}
}

func renderGovOpen(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.ParseUint(strings.TrimSpace(req.Query.Get("id")), 10, 64)
	if err != nil {
		res.Write("Enter a proposal number.\n")
		return
	}
	renderClub(res, &mux.Request{Query: url.Values{}}, anchorRoot(GovPrefix+strconv.FormatUint(id, 10)))
}

func renderAuthor(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write("Invalid address.\n")
		return
	}
	who := addr.String()
	if name := nameOf(addr); name != "" {
		who = "@" + name
	}
	res.Write(h1("Posts by " + who))
	res.Write(link("← Fork Club", selfURL) + "\n\n")
	posts := commons.AuthorPosts(addr, 0, 50)
	if len(posts) == 0 {
		res.Write("No posts yet.\n")
		return
	}
	for _, p := range posts {
		line := "- " + link(title(p), commons.PostURL(p.ID)) + " · " + md.InlineCode(p.Family) +
			" · block " + strconv.FormatInt(p.Height, 10)
		if p.Retracted {
			line += " · retracted"
		}
		res.Write(line + "\n")
	}
}

// --- pieces ---

func postBlock(c *Club, j judged, shown []*Club) string {
	p := j.Post
	idText := strconv.FormatUint(p.ID, 10)
	head := authorLink(p.Author) + " · block " + strconv.FormatInt(p.Height, 10) + " · " +
		link("#"+idText, commons.PostURL(p.ID))
	if p.Parent != 0 {
		head = strings.Repeat("↳ ", minInt(p.Depth, 4)) + head + " · reply to " +
			link("#"+strconv.FormatUint(p.Parent, 10), commons.PostURL(p.Parent))
	}
	head += " · " + link("Reply", composeURL(c, p.ID, threadURL(c, p.Root)))
	if !c.virtual {
		head += " · " + link("Moderate", selfURL+":c/"+c.ID+"/mod/"+idText)
	}

	out := "\n---\n\n" + head + "\n"
	if j.Failed {
		out += "\n*This lens's policy failed on this post, so only its labels decided.*\n"
	}
	elsewhere := ""
	if len(shown) > 0 {
		elsewhere = " Shown in " + lensLinks(shown, p.Root) + "."
	}
	switch j.Verdict {
	case policy.Hide:
		out += "\n*Hidden by this lens: " + sanitize.InlineText(reasons(j)) + ".* " +
			link("Read it in the commons", commons.PostURL(p.ID)) + "." + elsewhere + "\n"
	case policy.Collapse:
		out += "\n<gno-details summary=\"" + sanitize.HTMLEscape("Folded by this lens: "+reasons(j)) + "\">\n" +
			sanitize.Block(p.Body) + "\n</gno-details>\n"
		if elsewhere != "" {
			out += "\n" + strings.TrimSpace(elsewhere) + "\n"
		}
	default:
		out += sanitize.Block(p.Body)
	}
	return out
}

func lensLinks(lenses []*Club, root uint64) string {
	names := []string{}
	for _, l := range lenses {
		names = append(names, link(displayName(l), threadURL(l, root)))
	}
	return strings.Join(names, ", ")
}

// lensLine summarizes the rules of a lens.
func lensLine(c *Club) string {
	line := "Policy " + md.InlineCode(c.Policy)
	if v := policies.Get(c.Policy); v != nil {
		e := v.(*PolicyEntry)
		label := "source"
		if !e.Builtin {
			label = "unverified source"
		}
		line += " (" + link(label, sourceURL(e.Source)) + ")"
	}
	if c.virtual {
		return line + " · no moderators"
	}
	mods := []string{}
	for _, m := range c.Mods {
		mods = append(mods, authorLink(m))
	}
	return line + " · moderators: " + strings.Join(mods, ", ")
}

func reasons(j judged) string {
	parts := []string{}
	for _, l := range j.Labels {
		if l.Kind == policy.LabelPin {
			continue
		}
		s := l.Kind
		if l.Reason != "" {
			s += " (" + l.Reason + ")"
		}
		parts = append(parts, s)
	}
	if j.Post.Retracted {
		parts = append(parts, "retracted by the author")
	}
	if len(parts) == 0 {
		return "the policy's rule"
	}
	return strings.Join(parts, ", ")
}

// displayName is what a lens is called on pages: GovDAO proposals and other
// anchor roots get a readable name.
func displayName(c *Club) string {
	if !c.virtual {
		return c.Name
	}
	if id, ok := govID(c.Anchor); ok {
		return "GovDAO proposal #" + strconv.FormatInt(id, 10)
	}
	return "Discussion: " + c.Anchor
}

// familyRoot returns the lens a family is named after: the root club or
// the anchor root.
func familyRoot(family string) (*Club, bool) {
	if strings.HasPrefix(family, AnchorPrefix) {
		return lookupClub(family)
	}
	if strings.HasPrefix(family, ClubPrefix) {
		return lookupClub(strings.TrimPrefix(family, ClubPrefix))
	}
	return nil, false
}

// lensCount describes how many lenses a conversation has, counting up to
// maxLenses so that mass forking cannot make the home page expensive.
func lensCount(c *Club) string {
	n := len(familyLenses(c))
	if n >= maxLenses {
		return strconv.Itoa(maxLenses) + "+ lenses"
	}
	return plural(n, "lens", "lenses")
}

func authorLink(addr address) string {
	text := addr.String()
	if name := nameOf(addr); name != "" {
		text = "@" + name
	} else if len(text) > 14 {
		text = text[:8] + "…" + text[len(text)-4:]
	}
	return link(text, selfURL+":u/"+addr.String())
}

// title returns a post's first line, shortened. It only looks at the start
// of the body, because scanning a whole 4,000-byte body costs a lot of gas.
func title(p commons.Post) string {
	first := p.Body
	if len(first) > 400 {
		first = first[:400]
	}
	if i := strings.IndexByte(first, '\n'); i >= 0 {
		first = first[:i]
	}
	first = strings.TrimLeft(first, "#>*-_ \t")
	if first == "" {
		first = "Post #" + strconv.FormatUint(p.ID, 10)
	}
	return excerpt(first, 72)
}

// excerpt returns about n bytes of s on one line, cut at a character
// boundary. It cuts s first, because splitting a long body into words costs
// a lot of gas.
func excerpt(s string, n int) string {
	if len(s) > 4*n {
		s = s[:runeStart(s, 4*n)]
	}
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= n {
		return s
	}
	cut := s[:runeStart(s, n)]
	if i := strings.LastIndex(cut, " "); i > n/2 {
		cut = cut[:i]
	}
	return cut + "…"
}

// runeStart backs i up to the start of a UTF-8 character in s.
func runeStart(s string, i int) int {
	for i > 0 && i < len(s) && s[i]&0xC0 == 0x80 {
		i--
	}
	return i
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func orDash(s string) string {
	if s == "" {
		return "-"
	}
	return s
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// h1 and h2 build headings from text that may come from users.
func h1(text string) string { return md.H1(sanitize.InlineText(text)) }
func h2(text string) string { return md.H2(sanitize.InlineText(text)) }

// --- URLs ---

// link builds a markdown link. u must come from this realm's URL builders;
// the text is sanitized.
func link(text, u string) string {
	return "[" + sanitize.InlineText(text) + "](" + u + ")"
}

// sourceURL links to a package's source. Sources are validated as package
// paths at registration.
func sourceURL(pkgPath string) string {
	return "/" + strings.TrimPrefix(pkgPath, "gno.land/") + "$source"
}

func anchorURL(anchor string) string {
	return selfURL + ":a?anchor=" + url.QueryEscape(anchor)
}

func clubURL(c *Club) string {
	if c.virtual {
		return anchorURL(c.Anchor)
	}
	return selfURL + ":c/" + c.ID
}

func threadURL(c *Club, id uint64) string {
	if c.virtual {
		return selfURL + ":a/t/" + strconv.FormatUint(id, 10) + "?anchor=" + url.QueryEscape(c.Anchor)
	}
	return selfURL + ":c/" + c.ID + "/t/" + strconv.FormatUint(id, 10)
}

func forkURL(c *Club) string {
	if c.virtual {
		return selfURL + ":a/fork?anchor=" + url.QueryEscape(c.Anchor)
	}
	return selfURL + ":c/" + c.ID + "/fork"
}

func treeURL(c *Club) string {
	if c.virtual {
		return selfURL + ":a/tree?anchor=" + url.QueryEscape(c.Anchor)
	}
	return selfURL + ":c/" + c.ID + "/tree"
}

func composeURL(c *Club, parent uint64, back string) string {
	club := ""
	if !c.virtual {
		club = c.ID
	}
	return commons.ComposeURL(c.Family, club, c.Anchor, parent, back)
}

// anchorPageURL links to an on-chain anchor such as "gno.land/r/gov/dao:21".
func anchorPageURL(anchor string) string {
	if !strings.HasPrefix(anchor, "gno.land/") {
		return ""
	}
	rest := strings.TrimPrefix(anchor, "gno.land")
	for _, r := range rest {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			strings.ContainsRune("/:_.-", r)
		if !ok {
			return ""
		}
	}
	return rest
}

func withQuery(u, key, value string) string {
	sep := "?"
	if strings.Contains(u, "?") {
		sep = "&"
	}
	return u + sep + key + "=" + url.QueryEscape(value)
}
