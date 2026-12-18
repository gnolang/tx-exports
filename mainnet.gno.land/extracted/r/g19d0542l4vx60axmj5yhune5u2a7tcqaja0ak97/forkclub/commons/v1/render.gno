package commons

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/jeronimoalbi/mdform/v0"
	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// selfPkgPath is this realm's package path; selfURL is its gnoweb path,
// e.g. "/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1".
var selfPkgPath, selfURL string

func init() {
	selfPkgPath = unsafe.CurrentRealm().PkgPath()
	selfURL = strings.TrimPrefix(selfPkgPath, runtime.ChainDomain())
}

// Render serves the commons pages: the latest posts, a compose form and
// single posts. Clubs and threads live in lens realms. The router is built
// per call so it is not stored as realm state.
func Render(path string) string {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("compose", renderCompose)
	r.HandleFunc("p/{id}", renderPost)
	return r.Render(path)
}

// URL returns this realm's gnoweb path.
func URL() string {
	return selfURL
}

// ComposeURL returns a link to the compose page with its fields filled in.
// back, when it starts with "/", is shown as a link back to the caller.
func ComposeURL(family, club, anchor string, parent uint64, back string) string {
	q := "family=" + url.QueryEscape(family)
	if club != "" {
		q += "&club=" + url.QueryEscape(club)
	}
	if anchor != "" {
		q += "&anchor=" + url.QueryEscape(anchor)
	}
	if parent != 0 {
		q += "&parent=" + strconv.FormatUint(parent, 10)
	}
	if back != "" {
		q += "&back=" + url.QueryEscape(back)
	}
	return selfURL + ":compose?" + q
}

// PostURL returns the link to a single post in the commons.
func PostURL(id uint64) string {
	return selfURL + ":p/" + strconv.FormatUint(id, 10)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write(md.H1("Fork Club commons"))
	res.Write("Every Fork Club post lives here, permanently. Clubs are lenses over these posts: " +
		"they decide what to show, never what exists. Authors can retract a post but nobody can delete one.\n\n")
	res.Write(ufmt.Sprintf("**%d** posts so far.\n\n", Count()))
	res.Write(md.H2("Latest posts"))
	latest := Latest(20)
	if len(latest) == 0 {
		res.Write("No posts yet.\n")
		return
	}
	for _, p := range latest {
		res.Write("- " + link("#"+strconv.FormatUint(p.ID, 10), PostURL(p.ID)) +
			" · " + sanitize.InlineText(excerpt(p.Body, 80)) +
			" · " + md.InlineCode(p.Family) + " · block " + strconv.FormatInt(p.Height, 10) + "\n")
	}
}

func renderCompose(res *mux.ResponseWriter, req *mux.Request) {
	family := strings.TrimSpace(req.Query.Get("family"))
	club := strings.TrimSpace(req.Query.Get("club"))
	anchor := strings.TrimSpace(req.Query.Get("anchor"))
	back := req.Query.Get("back")
	var parent uint64
	if raw := req.Query.Get("parent"); raw != "" {
		n, err := strconv.ParseUint(raw, 10, 64)
		if err != nil {
			res.Write("Invalid parent post ID.\n")
			return
		}
		parent = n
	}
	if family == "" {
		res.Write(md.H1("New post"))
		res.Write("Open this page from a club or thread so the post knows where it belongs.\n")
		return
	}
	if !ValidKey(family, MaxFamilyLen) || (club != "" && !ValidKey(club, MaxClubLen)) ||
		(anchor != "" && !ValidKey(anchor, MaxAnchorLen)) {
		res.Write(md.H1("New post"))
		res.Write("This link has an invalid family, club or anchor.\n")
		return
	}

	if parent != 0 {
		res.Write(md.H1("Reply"))
	} else {
		res.Write(md.H1("New thread"))
	}
	if isSafeLocalURL(back) {
		res.Write(link("← Back", back) + "\n\n")
	}
	if parent != 0 {
		pp, ok := Get(parent)
		if !ok {
			res.Write("The post you are replying to does not exist.\n")
			return
		}
		res.Write("Replying to " + link("#"+strconv.FormatUint(parent, 10), PostURL(parent)) +
			" by " + md.InlineCode(pp.Author.String()) + ":\n")
		res.Write(sanitize.Blockquote(excerpt(pp.Body, 280)) + "\n")
	}

	form := mdform.New("exec", "Append")
	form.Input("family", "value", family, "readonly", "true", "description", "Conversation this post joins")
	form.Input("club", "value", club, "readonly", "true", "description", "Club you are posting from")
	if anchor != "" || parent != 0 {
		form.Input("anchor", "value", anchor, "readonly", "true", "description", "What the thread is about")
	} else {
		form.Input("anchor", "placeholder", "Optional: a path or ID this thread is about")
	}
	form.Input("parent", "type", mdform.InputTypeNumber, "value", strconv.FormatUint(parent, 10), "readonly", "true",
		"description", "Post you are replying to (0 starts a new thread)")
	form.Textarea("body", "placeholder", "Write in Markdown, up to 4,000 bytes", "required", "true", "rows", "8")
	res.Write(form.String() + "\n\n")
	res.Write("Your address is recorded as the author. Posts are permanent: you can retract one, but nobody can delete it.\n")
}

func renderPost(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	if err != nil {
		res.Write("Invalid post ID.\n")
		return
	}
	p, ok := Get(id)
	if !ok {
		res.Write("Post not found.\n")
		return
	}
	res.Write(md.H1("Post #" + strconv.FormatUint(p.ID, 10)))
	res.Write(md.BulletList([]string{
		"Author: " + link(p.Author.String(), "/u/"+p.Author.String()),
		"Family: " + md.InlineCode(p.Family),
		"Written in club: " + md.InlineCode(orDash(p.Club)),
		"About: " + md.InlineCode(orDash(p.Anchor)),
		"Block " + strconv.FormatInt(p.Height, 10) + ", " + formatTime(p.Time),
	}))
	if p.Meta != "" {
		res.Write("Metadata: " + md.InlineCode(p.Meta) + "\n\n")
	}
	if p.Parent != 0 {
		res.Write("In reply to " + link("#"+strconv.FormatUint(p.Parent, 10), PostURL(p.Parent)) + ".\n\n")
	}
	if p.Retracted {
		res.Write("> [!NOTE]\n> The author retracted this post.\n\n")
	}
	res.Write(sanitize.Block(p.Body))
	res.Write("\n" + link("Reply", ComposeURL(p.Family, p.Club, p.Anchor, p.ID, "")) +
		" · " + link("Retract (author only)", txlink.Realm(selfPkgPath).NewLink("Retract").AddArgs("id", strconv.FormatUint(p.ID, 10)).URL()) + "\n")
}

// excerpt returns about n bytes of s on one line. It cuts s first, because
// splitting a whole 4,000-byte body into words costs a lot of gas.
func excerpt(s string, n int) string {
	if len(s) > 4*n {
		i := 4 * n
		for i > 0 && s[i]&0xC0 == 0x80 { // back up to a rune boundary
			i--
		}
		s = s[:i]
	}
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= n {
		return s
	}
	i := n
	for i > 0 && s[i]&0xC0 == 0x80 {
		i--
	}
	cut := s[:i]
	if i := strings.LastIndex(cut, " "); i > n/2 {
		cut = cut[:i]
	}
	return cut + "…"
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func orDash(s string) string {
	if s == "" {
		return "-"
	}
	return s
}

// link builds a markdown link. url must come from this realm's own URL
// builders or pass isSafeLocalURL; the text is sanitized.
func link(text, url string) string {
	return "[" + sanitize.InlineText(text) + "](" + url + ")"
}

// isSafeLocalURL accepts only same-site paths made of URL-safe characters,
// so a crafted "back" parameter cannot break out of the link.
func isSafeLocalURL(s string) bool {
	if !strings.HasPrefix(s, "/") || strings.HasPrefix(s, "//") || len(s) > 512 {
		return false
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			strings.ContainsRune("/:_.-?=&%~+", r)
		if !ok {
			return false
		}
	}
	return true
}
