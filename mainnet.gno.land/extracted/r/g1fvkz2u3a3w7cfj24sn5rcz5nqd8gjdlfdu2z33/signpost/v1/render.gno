package signpost

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/linkcard/v1"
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
	b.WriteString(linkcard.Image("Signpost: a lantern-lit signpost at night, pointing to you, your links and your tips", heroSVG()) + "\n\n")
	b.WriteString("# Signpost\n\n")
	b.WriteString("**Your link-in-bio page, on Gno.land.** Claim a handle and you get a hanging sign with a gnome of your own, ")
	b.WriteString("your links as signpost arms, a guestbook, cheers, and a tip jar that pays your wallet directly. ")
	b.WriteString("Everything is drawn on chain and served by gnoweb: no website, no server, nothing to host.\n\n")

	b.WriteString("<gno-columns>\n\n")
	b.WriteString("## Claim your handle\n\n")
	b.WriteString(form("Register", "Claim your handle",
		input("handle", "", "handle, e.g. ada", false),
		input("name", "", "Display name (optional)", false),
	))
	b.WriteString("Your page goes live at `" + localPath("<handle>") + "` as soon as the transaction lands.\n\n")
	b.WriteString("<gno-columns-sep>\n\n")
	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Claim a handle.** If you own a gno.land username, the matching handle is yours alone and shows a ✓.\n")
	b.WriteString("2. **Add links and a theme** from the owner tools at the bottom of your page.\n")
	b.WriteString("3. **Share it.** Visitors cheer, sign your guestbook and tip you GNOT. Signpost keeps nothing.\n")
	b.WriteString("4. **Hang it anywhere.** Deploy the home template at `r/<you>/home` and your gno.land profile shows your sign.\n\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("| Pages | Cheers | Guestbook signatures | Tips | GNOT tipped |\n")
	b.WriteString("|---|---|---|---|---|\n")
	b.WriteString("| " + itoa(pages.Size()) + " | " + itoa(totalCheers) + " | " + itoa(totalSignatures) +
		" | " + itoa(totalTips) + " | " + linkcard.FormatUgnot(totalTipUgnot) + " |\n\n")

	newest := newestPages(RecentOnHome)
	top := topCheered(TopOnHome)
	if len(newest) > 0 {
		b.WriteString("<gno-columns>\n\n## Newest signs\n\n")
		for _, p := range newest {
			b.WriteString(pageLine(p, ""))
		}
		b.WriteString("[Browse all pages →](" + localPath("directory") + ")\n\n<gno-columns-sep>\n\n## Most cheered\n\n")
		if len(top) == 0 {
			b.WriteString("_No cheers yet. Visit a page and raise a mug._\n\n")
		}
		for i, p := range top {
			b.WriteString(pageLine(p, "#"+itoa(i+1)+" · "+plural(p.Cheers, "cheer")))
		}
		b.WriteString("</gno-columns>\n\n")
	}

	b.WriteString("## For builders\n\n")
	b.WriteString("Signpost is also a name service. Import this realm to show people instead of addresses:\n\n")
	b.WriteString("```go\nsignpost.DisplayName(addr)  // \"@ada\" or \"g1abcd…wxyz\"\nsignpost.AvatarOf(addr, 48) // their gnome, as a markdown image\nsignpost.ProfileOf(\"ada\")    // name, bio, links, stats, gno.land username\nsignpost.EmbedFor(addr)     // their whole sign, with working cheer/tip/sign buttons\n```\n\n")
	b.WriteString("The drawing kit is a separate stateless package, `" + linkcardPath() + "`: signs, signpost arms and gnomes for your own realm. ")
	b.WriteString("See also the [seven themes](" + localPath("themes") + ").\n")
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
	b.WriteString(cardBlock(p, true))

	b.WriteString("<gno-columns>\n\n")
	b.WriteString("## ✍️ Guestbook\n\n")
	b.WriteString(form("Sign", "Sign @"+p.Handle+"'s guestbook",
		input("handle", p.Handle, "", true),
		textarea("message", "Say something nice (up to "+itoa(MaxMessageLen)+" characters)"),
	))
	if len(p.Guestbook) == 0 {
		b.WriteString("_Nobody has signed yet. Be the first._\n\n")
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

	b.WriteString("<gno-columns-sep>\n\n")
	b.WriteString("## 🍺 Tavern tally\n\n")
	b.WriteString("- **" + plural(p.Cheers, "cheer") + "**\n")
	b.WriteString("- **" + linkcard.FormatUgnot(p.TipTotal) + " GNOT** tipped (" + plural(p.TipCount, "tip") + ")\n")
	b.WriteString("- **" + plural(p.Signatures, "signature") + "** in the guestbook\n")
	b.WriteString("- Open since " + p.Created.Format("Jan 2, 2006") + "\n\n")
	if len(p.Tips) > 0 {
		b.WriteString("### Recent tips\n\n")
		for i := len(p.Tips) - 1; i >= 0; i-- {
			t := p.Tips[i]
			line := "- " + personLink(t.From) + " · **" + linkcard.FormatUgnot(t.Amount) + " GNOT**"
			if t.Note != "" {
				line += ": " + linkcard.EscapeMarkdown(t.Note)
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("---\n\n")
	owner := p.Owner.String() // gnoweb links bare addresses to their /u page
	if u := registeredName(p.Owner); u != "" {
		owner = "[@" + u + "](/u/" + u + ") ✓ (gno.land username)"
	}
	b.WriteString("Owned by " + owner + " · [Make your own page](" + localPath("") + ") · [Browse pages](" + localPath("directory") + ")\n\n")
	b.WriteString("<gno-details summary=\"Owner tools: edit this page (only its owner can)\">\n\n")
	b.WriteString(form("SetProfile", "Edit name, bio and theme",
		input("name", p.Name, "Display name", false),
		input("bio", p.Bio, "Bio: a line or two about you", false),
		input("theme", p.Theme, "One of: "+strings.Join(linkcard.ThemeNames(), ", "), false),
	))
	b.WriteString(form("AddLink", "Add a link",
		input("label", "", "Link name painted on the sign, e.g. GitHub (not the address)", false),
		input("url", "", "Link address: https://…, mailto:… or a /r/ path", false),
	))
	b.WriteString("More: [move a link](" + self.Call("MoveLink", "from", "", "to", "") + ") · [remove a link](" +
		self.Call("RemoveLink", "position", "") + ") · [reroll your gnome](" + self.Call("SetAvatar", "seed", "") +
		") · [remove a guestbook message](" + self.Call("RemoveEntry", "n", "") + ") · [see all themes](" + localPath("themes") + ")\n\n")
	b.WriteString("</gno-details>\n")
	return b.String()
}

// personLink names an address: its Signpost page first, then its gno.land
// username, then a short form of the address linked to its /u page.
func personLink(addr address) string {
	if p := pageOf(addr); p != nil {
		return "[@" + p.Handle + "](" + localPath(p.Handle) + ")"
	}
	if u := registeredName(addr); u != "" {
		return "[@" + u + "](/u/" + u + ")"
	}
	return "[" + linkcard.ShortAddress(addr.String()) + "](/u/" + addr.String() + ")"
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
		b.WriteString("_No pages yet. [Claim the first one](" + self.Call("Register", "handle", "", "name", "") + ")._\n")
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
	b.WriteString("Seven ways to paint your sign. Each has its own colors and lettering; the wood grain is cut fresh for every handle, ")
	b.WriteString("and your gnome comes along to every theme. Click an arm or a button to switch (only your own page changes).\n\n")
	for _, t := range linkcard.Themes() {
		b.WriteString("### " + t.Title + " · `" + t.Name + "`\n\n")
		b.WriteString(linkcard.Card(linkcard.Profile{
			Name: "Gnome of the " + t.Title, Handle: "example", Bio: "This is how your page looks in the " + t.Title + " theme.",
			AvatarSeed: t.Name, Theme: t.Name, Badge: "12 cheers · 4 signatures · 2 tips",
		}) + "\n\n")
		b.WriteString(linkcard.Arm("A link, in "+t.Title, self.Call("SetTheme", "theme", t.Name), t.Name, 0) + "\n\n")
		b.WriteString(button("Use "+t.Title, self.Call("SetTheme", "theme", t.Name), "outline") + "\n\n")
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
		b.WriteString("[Claim it now](" + self.Call("Register", "handle", h, "name", "") + ").\n\n")
	} else {
		b.WriteString("That is not a page on Signpost.\n\n")
	}
	b.WriteString("[Back to Signpost](" + localPath("") + ")\n")
	return b.String()
}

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
	var b strings.Builder
	b.WriteString(`<svg xmlns="http://www.w3.org/2000/svg" width="720" height="280" viewBox="0 0 720 280" font-family="'Iowan Old Style','Palatino Linotype',Palatino,Georgia,serif">`)
	b.WriteString(`<defs>` +
		`<linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#0c1022"/><stop offset="0.7" stop-color="#2b1d33"/><stop offset="1" stop-color="#4a2a1c"/></linearGradient>` +
		`<radialGradient id="glow" cx="0.5" cy="0.5" r="0.5"><stop offset="0" stop-color="#ffcf6b" stop-opacity="0.75"/><stop offset="0.35" stop-color="#ffb547" stop-opacity="0.25"/><stop offset="1" stop-color="#ffb547" stop-opacity="0"/></radialGradient>` +
		`<radialGradient id="moon" cx="0.5" cy="0.5" r="0.5"><stop offset="0.55" stop-color="#fff4d6" stop-opacity="0.18"/><stop offset="1" stop-color="#fff4d6" stop-opacity="0"/></radialGradient>` +
		`<filter id="wood" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="0.01 0.35" numOctaves="3" seed="11"/><feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 -1.6 1.1"/></filter>` +
		`<clipPath id="sc"><rect width="720" height="280" rx="24"/></clipPath>` +
		`</defs><g clip-path="url(#sc)">`)
	b.WriteString(`<rect width="720" height="280" fill="url(#sky)"/>`)
	// Stars.
	for i, st := range [][3]int{{60, 30, 2}, {150, 62, 1}, {250, 24, 2}, {330, 52, 1}, {420, 18, 1}, {470, 70, 2}, {540, 36, 1}, {610, 22, 2}, {680, 58, 1}, {380, 90, 1}, {200, 100, 1}, {650, 110, 1}} {
		op := []string{"0.9", "0.55", "0.75"}[i%3]
		b.WriteString(`<circle cx="` + itoa(st[0]) + `" cy="` + itoa(st[1]) + `" r="` + itoa(st[2]) + `" fill="#fff8e6" fill-opacity="` + op + `"/>`)
	}
	// Moon and hills.
	b.WriteString(`<circle cx="640" cy="70" r="70" fill="url(#moon)"/><circle cx="640" cy="70" r="26" fill="#fff2cc"/><circle cx="650" cy="62" r="24" fill="#1a1530" fill-opacity="0.92"/>`)
	b.WriteString(`<path d="M0 238 Q120 206 250 226 T520 222 T720 214 V280 H0 Z" fill="#1d1410"/>` +
		`<path d="M0 252 Q160 232 340 248 T720 240 V280 H0 Z" fill="#120c09"/>`)
	// Lantern glow, post, arms.
	b.WriteString(`<circle cx="182" cy="150" r="92" fill="url(#glow)"/>`)
	b.WriteString(`<path d="M104 40 l12 -14 12 14 z" fill="#3d2714"/><rect x="104" y="40" width="24" height="210" fill="#5a3a1f"/>` +
		`<rect x="104" y="40" width="24" height="210" fill="#000" filter="url(#wood)" opacity="0.25"/><rect x="104" y="40" width="5" height="210" fill="#000" fill-opacity="0.3"/>`)
	arm := func(x, y, w int, right bool, fill, ink, label string) {
		var d string
		if right {
			d = "M" + itoa(x) + " " + itoa(y) + " h" + itoa(w) + " l22 19 -22 19 h-" + itoa(w) + " z"
		} else {
			d = "M" + itoa(x+w) + " " + itoa(y) + " h-" + itoa(w) + " l-22 19 22 19 h" + itoa(w) + " z"
		}
		b.WriteString(`<path d="` + d + `" transform="translate(2 3)" fill="#000" fill-opacity="0.35"/><path d="` + d + `" fill="` + fill + `"/>` +
			`<path d="` + d + `" fill="#000" filter="url(#wood)" opacity="0.18"/><path d="` + d + `" fill="none" stroke="#000" stroke-opacity="0.4"/>`)
		tx := x + 16
		if !right {
			tx = x + 10
		}
		b.WriteString(`<text x="` + itoa(tx) + `" y="` + itoa(y+26) + `" font-size="17" font-weight="700" letter-spacing="2" fill="` + ink + `">` + label + `</text>`)
	}
	arm(116, 58, 116, true, "#ffb547", "#2b1a0e", "YOU")
	arm(10, 106, 108, false, "#e8c99b", "#2b1a0e", "LINKS")
	arm(116, 154, 116, true, "#c96f3b", "#fff4e0", "TIPS")
	// Lantern on a hook.
	b.WriteString(`<path d="M128 112 h44 v8" fill="none" stroke="#2b2b30" stroke-width="3"/>` +
		`<path d="M162 124 h20 l-3 26 h-14 z" fill="#ffd57a"/><path d="M160 122 h24 v4 h-24 z M164 150 h16 v4 h-16 z" fill="#2b2b30"/>` +
		`<path d="M168 128 v18 M176 128 v18" stroke="#2b2b30" stroke-width="1.5"/>`)
	// A gnome resting by the post.
	b.WriteString(`<g transform="translate(150 182) scale(0.55)">` + gnomeOf("signpost") + `</g>`)
	// Title.
	b.WriteString(`<text x="302" y="132" font-size="68" font-weight="700" fill="#000" fill-opacity="0.45">Signpost</text>` +
		`<text x="298" y="128" font-size="68" font-weight="700" fill="#fff1d6">Signpost</text>` +
		`<text x="300" y="166" font-size="21" fill="#e8c99b" font-style="italic">your link-in-bio page, hung on Gno.land</text>` +
		`<path d="M300 186 h120 M436 186 h120" stroke="#ffb547" stroke-opacity="0.6" stroke-width="1.5"/><path d="M428 181 l5 5 -5 5 -5 -5 z" fill="#ffb547"/>`)
	b.WriteString(`</g></svg>`)
	return b.String()
}

func gnomeOf(seed string) string {
	// Strip the outer <svg> wrapper so the gnome can be placed inside another SVG.
	s := linkcard.GnomeSVG(seed, 120)
	start := strings.Index(s, ">") + 1
	end := strings.LastIndex(s, "</svg>")
	return s[start:end]
}

// cardBlock draws a page's sign, its links as signpost arms, and the
// cheer and tip buttons (plus a sign-the-guestbook button when shown
// outside the page, which has its own form). Pages and Embed share it.
func cardBlock(p *page, onPage bool) string {
	var b strings.Builder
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
	// The links stack into one signpost: consecutive arms on a shared post.
	for i, l := range p.Links {
		b.WriteString(linkcard.Arm(l.Label, l.URL, p.Theme, i) + "\n")
	}
	b.WriteString("\n")

	b.WriteString(button("🍺 Cheer", self.Call("Cheer", "handle", p.Handle), "") + "\n")
	b.WriteString(button("💰 Tip 1 GNOT", self.NewLink("Tip").AddArgs("handle", p.Handle, "note", "").SetSend("1000000ugnot").URL(), "success") + "\n")
	if !onPage {
		// Pages have an inline guestbook form instead.
		b.WriteString(button("✍️ Sign the guestbook", self.Call("Sign", "handle", p.Handle, "message", ""), "outline") + "\n")
	}
	b.WriteString("\n")
	return b.String()
}

// ---------------------------------------------------------------- gnoweb UI

// formPath is Signpost's path as gnoweb forms expect it, so forms rendered
// inside other realms (Embed) still call Signpost.
func formPath() string { return strings.TrimPrefix(selfPath, runtime.ChainDomain()+"/") }

// attr escapes a value for a gnoweb component attribute.
func attr(s string) string { return sanitize.HTMLEscape(s) }

// button renders a gnoweb button. href must be a URL Signpost built (a
// txlink); variant may be "" or one of gnoweb's (outline, success, ...).
func button(label, href, variant string) string {
	v := ""
	if variant != "" {
		v = ` variant="` + variant + `"`
	}
	return `<gno-button href="` + href + `" label="` + attr(label) + `"` + v + ` />`
}

// form renders a gnoweb form calling fn on Signpost. Field order must
// match fn's parameters.
func form(fn, title string, fields ...string) string {
	return `<gno-form exec="` + fn + `" path="` + formPath() + `">` + "\n" +
		strings.Join(fields, "\n") + "\n</gno-form>\n\n"
}

func input(name, value, description string, readonly bool) string {
	s := `<gno-input name="` + name + `"`
	if value != "" {
		s += ` value="` + attr(value) + `"`
	}
	if description != "" {
		s += ` placeholder="` + attr(description) + `"`
	}
	if readonly {
		s += ` readonly="true"`
	}
	return s + ` />`
}

func textarea(name, placeholder string) string {
	return `<gno-textarea name="` + name + `" rows="3" placeholder="` + attr(placeholder) + `" />`
}
