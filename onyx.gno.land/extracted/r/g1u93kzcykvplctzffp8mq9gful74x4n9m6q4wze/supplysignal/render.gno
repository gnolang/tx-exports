package supplysignal

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/foreign/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const pageSize = 6

var boardPath string

func init(cur realm) {
	// Local links stay on the visitor's network, even under a new namespace.
	boardPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// Render is read-only. Use :needs, :offers, :fulfilled, :all/2, :post/1,
// :new/need, :new/offer or :safety after the realm path in gnoweb.
func Render(path string) string {
	if len(path) > 64 {
		return notFound()
	}
	path, _, _ = strings.Cut(path, "?")
	path = strings.Trim(path, "/")
	switch path {
	case "new", "new/need":
		return compose(need)
	case "new/offer":
		return compose(offer)
	case "safety":
		return safetyPage()
	case "":
		path = "all"
	}

	section, arg, _ := strings.Cut(path, "/")
	if section == "post" {
		p, ok := lookup(positive(arg))
		if !ok {
			return notFound()
		}
		return detail(p)
	}
	page := 1
	if arg != "" {
		page = positive(arg)
	}
	switch section {
	case "all":
		return board(section, &posts, page)
	case "needs":
		return board(section, &openNeeds, page)
	case "offers":
		return board(section, &openOffers, page)
	case "fulfilled":
		return board(section, &closed, page)
	}
	return notFound()
}

func positive(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 || strconv.Itoa(n) != s {
		return 0
	}
	return n
}

func back() string {
	return "[← SupplySignal](" + boardPath + ")\n\n"
}

func notFound() string {
	return back() + "## Not found\n\nCheck the post ID or return to the board."
}

func tab(active, route, label string, count int) string {
	label += " (" + strconv.Itoa(count) + ")"
	if active == route {
		return "**" + label + "**"
	}
	return "[" + label + "](" + boardPath + ":" + route + ")"
}

func board(section string, index *avl.Tree, page int) string {
	count := index.Size()
	pages := 1
	if count > 0 {
		pages = 1 + (count-1)/pageSize
	}
	if page < 1 || page > pages {
		return notFound()
	}

	var b strings.Builder
	b.WriteString(`# <gno-icon name="signal" /> SupplySignal

Ask for supplies or share what you have with your community.

<gno-button href="` + boardPath + `:new/need" label="Post a need" variant="info" /> <gno-button href="` + boardPath + `:new/offer" label="Make an offer" variant="success" />   [Safe use](` + boardPath + `:safety)

`)
	b.WriteString(tab(section, "all", "All posts", posts.Size()) + "   ")
	b.WriteString(tab(section, "needs", "Open needs", openNeeds.Size()) + "   ")
	b.WriteString(tab(section, "offers", "Open offers", openOffers.Size()) + "   ")
	b.WriteString(tab(section, "fulfilled", "Fulfilled", closed.Size()) + "\n\n")

	if count == 0 {
		if posts.Size() == 0 {
			b.WriteString("<gno-frame>\n\n### No posts yet\n\nStart the board with a need or an offer. Use a broad area and leave out personal details.\n\n</gno-frame>\n\n")
		} else {
			b.WriteString("No posts in this view. [See all posts](" + boardPath + ")\n\n")
		}
	}

	// Two cards per row. GetByIndex seeks directly to this page, newest first.
	last := count - 1 - (page-1)*pageSize
	for i := 0; i < pageSize && i <= last; i++ {
		if i%2 == 0 {
			b.WriteString("<gno-columns>\n\n")
		} else {
			b.WriteString("<gno-columns-sep>\n\n")
		}
		key, _ := index.GetByIndex(last - i)
		p := posts.Get(key).(post)
		b.WriteString("<gno-frame>\n\n### " + headline(p) + submitted(p))
		owner := p.Owner.String()
		b.WriteString(`<gno-icon name="wallet" label="Posting wallet" /> ` + "`" + owner[:7] + "…" + owner[len(owner)-5:] + "`   ")
		b.WriteString("[View post →](" + boardPath + ":post/" + strconv.Itoa(p.ID) + ")\n\n</gno-frame>\n\n")
		if i%2 == 1 || i == last {
			b.WriteString("</gno-columns>\n\n")
		}
	}
	if pages > 1 {
		link := boardPath + ":" + section + "/"
		if page > 1 {
			b.WriteString("[← Newer](" + link + strconv.Itoa(page-1) + ")   ")
		}
		b.WriteString("Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
		if page < pages {
			b.WriteString("   [Older →](" + link + strconv.Itoa(page+1) + ")")
		}
		b.WriteString("\n\n")
	}
	b.WriteString("*Public and permanent. Only the posting wallet can mark a post fulfilled.*")
	return b.String()
}

func headline(p post) string {
	icon := "hand"
	if p.Kind == offer {
		icon = "gift"
	}
	status := p.Status
	if p.Status == fulfilled {
		status = "✓ " + status
	}
	return `<gno-icon name="` + icon + `" /> ` + p.Kind + " #" + strconv.Itoa(p.ID) + "  ·  `" + status + "`"
}

// No free-form user data in chrome, form attributes or route links. Escape
// within the correct Markdown context and label each contribution separately.
func submitted(p post) string {
	body := "**" + sanitize.InlineText(p.Category) + "** · " + sanitize.InlineText(p.Area)
	body += "\n\n" + sanitize.InlineText(p.Description)
	if p.ContactLink != "" {
		body += "\n\nGroup contact: [" + sanitize.InlineText(p.ContactLink) + "](" + sanitize.URL(p.ContactLink) + ")"
	}
	return foreign.ForeignWithLabel("User-submitted · unverified", body)
}

func detail(p post) string {
	out := back() + "# " + headline(p) + submitted(p)
	out += "**Posting wallet**   `" + p.Owner.String() + "`\n\n"
	if p.ContactLink == "" {
		out += "No contact link provided.\n\n"
	} else {
		out += "External links are not verified. Never share wallet secrets or send money.\n\n"
	}
	if p.Status == fulfilled {
		return out + "> [!SUCCESS] Fulfilled\n> The posting wallet closed this post. It stays on the public board."
	}
	return out + `## Mark fulfilled

Only the posting wallet can sign this update. It cannot be undone. Submit to prepare the command, sign it, then refresh this page.

<gno-form exec="MarkFulfilled">
<gno-input name="id" type="number" placeholder="Post ID" value="` + strconv.Itoa(p.ID) + `" readonly="true" />
</gno-form>`
}

func compose(kind string) string {
	return back() + `# New post

> [!WARNING] Public and permanent
> No names, home addresses, phone numbers, email, health details or other private information. Even failed transactions can be public.

Use words, not digits. Give a city or district only. [Posting rules](` + boardPath + `:safety)

<gno-form exec="CreatePost">
<gno-select name="kind" value="Need" required="true" selected="` + strconv.FormatBool(kind == need) + `" />
<gno-select name="kind" value="Offer" selected="` + strconv.FormatBool(kind == offer) + `" />
<gno-input name="category" placeholder="Category · e.g. School supplies" required="true" />
<gno-input name="area" placeholder="Broad area · e.g. West District" required="true" />
<gno-input name="description" placeholder="Short description · item details only" required="true" />
<gno-input name="contact" placeholder="Optional · public HTTPS group link" />
</gno-form>

Submit to prepare the command. Check the network, arguments and fees before signing. Leave Send empty. Your post starts **Open**. Only this wallet can close it.`
}

func safetyPage() string {
	return back() + `# Safe use

**Post items, not identities.** A wallet address, the post and its history are public. Marking a post fulfilled does not erase anything.

- Use a category (32 bytes), a city or district (48 bytes), and a short description (180 bytes). Use letters and spaces, not digits. Spell out quantities.
- Leave out exact locations, home addresses, names, phones, email, IDs, health and financial details. Never type secrets, even in a draft transaction.
- An optional contact must be a public group page (120 bytes). Use HTTPS, a simple domain and up to two path segments. No digits, tracking parameters or invitations with private tokens.
- Posts and links are user-submitted, not verified. Do not send money or connect a wallet to a contact site. Coordinate privately through a trusted group.
- This board is not monitored for emergencies. Use local emergency services for urgent help.

**Using the board**

Reading is public. Publishing and marking fulfilled require signed calls and can incur network fees and storage deposits. There are no board payments. Open a post to see its full wallet address or prepare its one-way status update.`
}
