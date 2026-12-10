package signpost

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/linkcard"
)

// Render draws Signpost in gnoweb.
//
//	""                -> home: claim a page, newest pages, most cheered
//	"<handle>"        -> that person's page
//	"directory?p=2"   -> every page, newest first
//	"themes"          -> theme gallery
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	route = strings.Trim(route, "/")
	switch route {
	case "":
		return renderHome()
	case "directory":
		return renderDirectory(queryInt(query, "p", 1))
	case "themes":
		return renderThemes()
	}
	if p := getPage(strings.ToLower(route)); p != nil {
		return renderPage(p)
	}
	return renderMissing(route)
}

// ---------------------------------------------------------------- home

func renderHome() string {
	var b strings.Builder
	b.WriteString(linkcard.Image("Signpost: your link-in-bio page on Gno.land", heroSVG()) + "\n\n")
	b.WriteString("# Signpost\n\n")
	b.WriteString("**Your link-in-bio page, on Gno.land.** One transaction gives you a page with a gnome of your own, ")
	b.WriteString("your links, cheers, a guestbook and a tip jar that pays you directly.\n\n")

	b.WriteString("[**Claim your page →**](" + txlink.Call("Register", "handle", "", "name", "") + ")")
	b.WriteString(" · [Browse all pages](" + localPath("directory") + ")")
	b.WriteString(" · [See the themes](" + localPath("themes") + ")\n\n")

	b.WriteString("| Pages | Cheers | Guestbook signatures | Tips | GNOT tipped |\n")
	b.WriteString("|---|---|---|---|---|\n")
	b.WriteString("| " + itoa(pages.Size()) + " | " + itoa(totalCheers) + " | " + itoa(totalSignatures) +
		" | " + itoa(totalTips) + " | " + linkcard.FormatUgnot(totalTipUgnot) + " |\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Claim a handle** with [`Register`](" + txlink.Call("Register", "handle", "", "name", "") + "). Your page goes live at `" + localPath("<handle>") + "`.\n")
	b.WriteString("2. **Add links** with [`AddLink`](" + txlink.Call("AddLink", "label", "", "url", "https://") + ") and pick a look with [`SetTheme`](" + txlink.Call("SetTheme", "theme", "midnight") + ").\n")
	b.WriteString("3. **Share it.** Visitors can cheer, sign your guestbook and tip you GNOT. Tips go straight to your wallet: Signpost keeps nothing.\n\n")

	newest := newestPages(RecentOnHome)
	if len(newest) > 0 {
		b.WriteString("## Newest pages\n\n")
		for _, p := range newest {
			b.WriteString(pageLine(p, ""))
		}
		b.WriteString("\n")
	}

	top := topCheered(TopOnHome)
	if len(top) > 0 {
		b.WriteString("## Most cheered\n\n")
		for i, p := range top {
			b.WriteString(pageLine(p, "#"+itoa(i+1)+" · "+plural(p.Cheers, "cheer")))
		}
		b.WriteString("\n")
	}

	b.WriteString("## For builders\n\n")
	b.WriteString("Signpost is also a name service. Import this realm to show people instead of addresses:\n\n")
	b.WriteString("```go\nsignpost.DisplayName(addr)     // \"@ada\" or \"g1abcd…wxyz\"\nsignpost.AvatarOf(addr, 48)    // their gnome, as a markdown image\nsignpost.ProfileOf(\"ada\")       // name, bio, links, stats\n```\n\n")
	b.WriteString("The drawing code is a separate package, `" + linkcardPath() + "`, with no state: use its cards, buttons and gnomes in your own realm.\n")
	return b.String()
}

// pageLine draws a page as a clickable one-line card, in its own theme.
func pageLine(p *page, badge string) string {
	if badge == "" && p.Cheers > 0 {
		badge = plural(p.Cheers, "cheer")
	}
	return linkcard.MiniCard(linkcard.Profile{
		Name: p.Name, Handle: p.Handle, Bio: p.Bio,
		AvatarSeed: p.AvatarSeed, Theme: p.Theme, Badge: badge,
	}, localPath(p.Handle)) + "\n\n"
}

// plural renders "1 cheer", "2 cheers".
func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return itoa(n) + " " + word + "s"
}

// newestPages returns up to n visible pages, newest first.
func newestPages(n int) []*page {
	var out []*page
	recent.ReverseIterate("", "", func(_ string, v any) bool {
		if p := getPage(v.(string)); p != nil && !p.Hidden {
			out = append(out, p)
		}
		return len(out) >= n
	})
	return out
}

// topCheered returns up to n visible pages with at least one cheer, most
// cheered first, older pages first on ties.
func topCheered(n int) []*page {
	var top []*page
	scanned := 0
	recent.Iterate("", "", func(_ string, v any) bool {
		scanned++
		p := getPage(v.(string))
		if p == nil || p.Hidden || p.Cheers == 0 {
			return scanned >= maxRenderScan
		}
		// Insertion into a short sorted list.
		pos := len(top)
		for pos > 0 && top[pos-1].Cheers < p.Cheers {
			pos--
		}
		if pos < n {
			top = append(top, nil)
			copy(top[pos+1:], top[pos:])
			top[pos] = p
			if len(top) > n {
				top = top[:n]
			}
		}
		return scanned >= maxRenderScan
	})
	return top
}

// ---------------------------------------------------------------- page

func renderPage(p *page) string {
	var b strings.Builder
	if p.Hidden {
		b.WriteString("> **This page was hidden by the Signpost moderator** and is not listed on the home page or in the directory.\n\n")
	}
	badge := plural(p.Cheers, "cheer") + " · " + plural(p.Signatures, "signature") + " · " + plural(p.TipCount, "tip")
	b.WriteString(linkcard.Card(linkcard.Profile{
		Name: p.Name, Handle: p.Handle, Bio: p.Bio,
		AvatarSeed: p.AvatarSeed, Theme: p.Theme, Badge: badge,
	}) + "\n\n")
	// The card shows two lines of bio; print the full bio when it is longer.
	if len([]rune(p.Bio)) > 80 {
		b.WriteString(linkcard.EscapeMarkdown(p.Bio) + "\n\n")
	}

	if len(p.Links) == 0 {
		b.WriteString("_No links yet._\n\n")
	}
	for _, l := range p.Links {
		b.WriteString(linkcard.Button(l.Label, l.URL, p.Theme) + "\n\n")
	}

	b.WriteString("[🍺 Cheer](" + txlink.Call("Cheer", "handle", p.Handle) + ")")
	b.WriteString(" · [💰 Tip 1 GNOT](" + txlink.NewLink("Tip").AddArgs("handle", p.Handle, "note", "").SetSend("1000000ugnot").URL() + ")")
	b.WriteString(" · [✍️ Sign the guestbook](" + txlink.Call("Sign", "handle", p.Handle, "message", "") + ")\n\n")

	b.WriteString("**" + plural(p.Cheers, "cheer") + "** · **" + linkcard.FormatUgnot(p.TipTotal) + " GNOT** tipped (" +
		plural(p.TipCount, "tip") + ") · joined " + p.Created.Format("Jan 2, 2006") + "\n\n")

	b.WriteString("## Guestbook\n\n")
	if len(p.Guestbook) == 0 {
		b.WriteString("_Nobody has signed yet. [Be the first](" + txlink.Call("Sign", "handle", p.Handle, "message", "") + ")._\n\n")
	} else {
		shown := 0
		for i := len(p.Guestbook) - 1; i >= 0 && shown < 20; i-- {
			e := p.Guestbook[i]
			b.WriteString("- " + personLink(e.Author) + ": " + linkcard.EscapeMarkdown(e.Message) +
				" _(" + e.Time.Format("Jan 2") + ")_\n")
			shown++
		}
		if len(p.Guestbook) > shown {
			b.WriteString("\n_" + itoa(len(p.Guestbook)-shown) + " older messages are kept on chain._\n")
		}
		b.WriteString("\n")
	}

	if len(p.Tips) > 0 {
		b.WriteString("## Recent tips\n\n")
		for i := len(p.Tips) - 1; i >= 0; i-- {
			t := p.Tips[i]
			line := "- " + personLink(t.From) + " tipped **" + linkcard.FormatUgnot(t.Amount) + " GNOT**"
			if t.Note != "" {
				line += ": " + linkcard.EscapeMarkdown(t.Note)
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("Owned by `" + p.Owner.String() + "` · [Make your own page](" + localPath("") + ") · [Browse pages](" + localPath("directory") + ")\n\n")
	b.WriteString("### Owner tools\n\n")
	b.WriteString("- [Edit name, bio and theme](" + txlink.Call("SetProfile", "name", p.Name, "bio", p.Bio, "theme", p.Theme) + ")\n")
	b.WriteString("- [Add a link](" + txlink.Call("AddLink", "label", "", "url", "https://") + ")\n")
	b.WriteString("- [Reroll your gnome](" + txlink.Call("SetAvatar", "seed", "") + ")\n")
	b.WriteString("- [Move a link](" + txlink.Call("MoveLink", "from", "", "to", "") + ") · [Remove a link](" + txlink.Call("RemoveLink", "position", "") + ")\n")
	b.WriteString("- [Remove a guestbook message](" + txlink.Call("RemoveEntry", "n", "") + ")\n")
	return b.String()
}

func personLink(addr address) string {
	if p := pageOf(addr); p != nil {
		return "[@" + p.Handle + "](" + localPath(p.Handle) + ")"
	}
	return "`" + linkcard.ShortAddress(addr.String()) + "`"
}

// ---------------------------------------------------------------- directory

func renderDirectory(n int) string {
	if n < 1 {
		n = 1
	}
	var b strings.Builder
	b.WriteString("# All Signpost pages\n\n")
	visible := []*page{}
	recent.ReverseIterate("", "", func(_ string, v any) bool {
		if p := getPage(v.(string)); p != nil && !p.Hidden {
			visible = append(visible, p)
		}
		return false
	})
	total := len(visible)
	pagesCount := (total + DirectoryPage - 1) / DirectoryPage
	if total == 0 {
		b.WriteString("_No pages yet. [Claim the first one](" + txlink.Call("Register", "handle", "", "name", "") + ")._\n")
		return b.String()
	}
	if n > pagesCount {
		n = pagesCount
	}
	start := (n - 1) * DirectoryPage
	end := start + DirectoryPage
	if end > total {
		end = total
	}
	b.WriteString(itoa(total) + " pages, newest first.\n\n")
	for _, p := range visible[start:end] {
		b.WriteString(pageLine(p, ""))
	}
	b.WriteString("\n")
	if pagesCount > 1 {
		if n > 1 {
			b.WriteString("[← Newer](" + localPath("directory?p="+itoa(n-1)) + ") ")
		}
		b.WriteString("Page " + itoa(n) + " of " + itoa(pagesCount))
		if n < pagesCount {
			b.WriteString(" [Older →](" + localPath("directory?p="+itoa(n+1)) + ")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// ---------------------------------------------------------------- themes

func renderThemes() string {
	var b strings.Builder
	b.WriteString("# Themes\n\n")
	b.WriteString("Pick one with [`SetTheme`](" + txlink.Call("SetTheme", "theme", "") + "). Your gnome comes along to every theme.\n\n")
	for _, t := range linkcard.Themes() {
		b.WriteString("### " + t.Title + " · `" + t.Name + "`\n\n")
		b.WriteString(linkcard.Card(linkcard.Profile{
			Name: "Gnome of the " + t.Title, Handle: "example", Bio: "This is how your page looks in the " + t.Title + " theme.",
			AvatarSeed: t.Name, Theme: t.Name, Badge: "12 cheers · 4 signatures · 2 tips",
		}) + "\n\n")
		b.WriteString("[Use " + t.Title + "](" + txlink.Call("SetTheme", "theme", t.Name) + ")\n\n")
	}
	return b.String()
}

// ---------------------------------------------------------------- misc

func renderMissing(route string) string {
	h := strings.ToLower(route)
	var b strings.Builder
	b.WriteString("# No page here yet\n\n")
	if checkHandle(h) == "" {
		b.WriteString("Nobody has claimed **@" + h + "**. ")
		b.WriteString("[Claim it now](" + txlink.Call("Register", "handle", h, "name", "") + ").\n\n")
	} else {
		b.WriteString("That is not a page on Signpost.\n\n")
	}
	b.WriteString("[Back to Signpost](" + localPath("") + ")\n")
	return b.String()
}

// selfPath is this realm's package path, captured while it is deployed.
var selfPath = unsafe.CurrentRealm().PkgPath()

// localPath returns the gnoweb path of a Signpost route, e.g. "/r/x/signpost:ada".
func localPath(route string) string {
	base := strings.TrimPrefix(selfPath, runtime.ChainDomain())
	if route == "" {
		return base
	}
	return base + ":" + route
}

func linkcardPath() string {
	// The linkcard package lives next to this realm, under /p/.
	pkg := selfPath
	pkg = strings.Replace(pkg, "/r/", "/p/", 1)
	if i := strings.LastIndex(pkg, "/"); i >= 0 {
		pkg = pkg[:i]
	}
	return pkg + "/linkcard"
}

func queryInt(query, key string, def int) int {
	for _, kv := range strings.Split(query, "&") {
		parts := strings.SplitN(kv, "=", 2)
		if len(parts) == 2 && parts[0] == key {
			if n, err := strconv.Atoi(parts[1]); err == nil {
				return n
			}
		}
	}
	return def
}

func heroSVG() string {
	return `<svg xmlns="http://www.w3.org/2000/svg" width="720" height="200" viewBox="0 0 720 200" font-family="ui-serif,Georgia,serif">` +
		`<defs><linearGradient id="h" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#3b2414"/><stop offset="1" stop-color="#7a4a22"/></linearGradient></defs>` +
		`<rect width="720" height="200" rx="24" fill="url(#h)"/>` +
		// A wooden signpost.
		`<rect x="96" y="70" width="12" height="118" rx="3" fill="#c08a4a"/>` +
		`<path d="M40 56 h110 l18 16 -18 16 h-110 z" fill="#ffb547"/>` +
		`<path d="M164 104 h-110 l-18 16 18 16 h110 z" fill="#e8c99b"/>` +
		`<text x="56" y="78" font-size="16" font-weight="700" fill="#2b1a0e">YOU →</text>` +
		`<text x="68" y="126" font-size="16" font-weight="700" fill="#2b1a0e">← LINKS</text>` +
		`<text x="230" y="96" font-size="54" font-weight="700" fill="#fff4e0">Signpost</text>` +
		`<text x="232" y="134" font-size="20" fill="#e8c99b">Your link-in-bio page, on Gno.land.</text>` +
		`<g transform="translate(588 46) scale(0.9)">` + gnomeOf("signpost") + `</g>` +
		`</svg>`
}

func gnomeOf(seed string) string {
	// Strip the outer <svg> wrapper so the gnome can be placed inside another SVG.
	s := linkcard.GnomeSVG(seed, 120)
	start := strings.Index(s, ">") + 1
	end := strings.LastIndex(s, "</svg>")
	return s[start:end]
}
