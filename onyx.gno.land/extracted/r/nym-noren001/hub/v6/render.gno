package hub

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-noren001/noren/v2"
	"gno.land/r/sys/users"
)

// webPath is this realm's gnoweb path, used in transaction links.
const webPath = "/r/nym-noren001/hub/v6"

// BlockSeconds is the average block time used to say how long a goal has
// left in days and hours; the block count stays the exact rule.
const BlockSeconds int64 = 44 // tenths of a second (4.4 s)

// gnot formats ugnot as GNOT with up to six decimals: 2500000 -> "2.5".
func gnot(ugnot int64) string {
	whole, frac := ugnot/1_000_000, ugnot%1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0")
}

// who shows an address as its registered gno.land name when it has one.
// gnoweb turns @name and g1... addresses into profile links.
func who(addr address) string {
	if u := users.ResolveAddress(addr); u != nil && !u.IsDeleted() {
		return "@" + u.Name()
	}
	return addr.String()
}

// txLink is a gnoweb transaction link: it opens the call page with the
// arguments filled in, and Adena signs it from there.
func txLink(fn string, args [][2]string, sendUgnot int64) string {
	var b strings.Builder
	b.WriteString(webPath + "$help&func=" + fn)
	for _, a := range args {
		b.WriteString("&" + a[0] + "=" + a[1])
	}
	if sendUgnot > 0 {
		b.WriteString("&.send=" + strconv.FormatInt(sendUgnot, 10) + "ugnot")
	}
	return b.String()
}

func button(label, href string) string {
	return `<gno-button href="` + noren.Attr(href) + `" label="` + noren.Attr(label) + `" />`
}

// bar draws a progress bar out of ten blocks, with the percentage in words so
// it reads in any theme.
func bar(part, whole int64) string {
	n, pct := 0, int64(0)
	if whole > 0 {
		n = int(part * 10 / whole)
		pct = part * 100 / whole
	}
	if n > 10 {
		n = 10
	}
	return strings.Repeat("▰", n) + strings.Repeat("▱", 10-n) + " " + strconv.FormatInt(pct, 10) + "%"
}

// plural writes "1 backer", "2 backers".
func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

// blocksLeft says how long a goal has left in days or hours (an estimate from
// the average block time), with the exact block count it is decided by.
func blocksLeft(deadline int64) string {
	left := deadline - runtime.ChainHeight()
	if left <= 0 {
		return "ended"
	}
	secs := left * BlockSeconds / 10
	about := ""
	switch {
	case secs >= 2*86_400:
		about = "about " + strconv.FormatInt(secs/86_400, 10) + " days left"
	case secs >= 2*3_600:
		about = "about " + strconv.FormatInt(secs/3_600, 10) + " hours left"
	default:
		about = "about " + strconv.FormatInt(secs/60+1, 10) + " min left"
	}
	return about + " (" + strconv.FormatInt(left, 10) + " blocks)"
}

// closedGoal writes what a closed goal's backers can still do.
func closedGoal(b *strings.Builder, g *goal, page [2]string) {
	status := goalStatus(g)
	what := "This goal closed without reaching its target."
	if status == goalCancelled {
		what = "This goal was cancelled."
	} else if status == "unclaimed" {
		what = "This goal reached its target but was never withdrawn."
	}
	refund := button("Take my pledge back", txLink("Refund", [][2]string{page, {"goalID", strconv.Itoa(g.id)}}, 0))
	switch {
	case held(g) > 0:
		b.WriteString(what + " Backers: " + refund + "\n\n")
	case g.raised > 0:
		b.WriteString(what + " Every pledge has been taken back.\n\n")
	default:
		b.WriteString(what + " Nobody had pledged.\n\n")
	}
}

// PageBlocks returns the markdown a home realm shows under its links: the tip
// buttons, the goal, the wishlist, recent supporters, reactions and the ema
// wall. Every fan action is a transaction link to this hub, so it works from
// gnoweb with no Noren site.
func PageBlocks(pageAddr string) string {
	p := getPage(pageAddr)
	if p == nil {
		return "> [!NOTE]\n> This page has not opened its Noren tips yet.\n"
	}
	u, _ := noren.UnitByKey(p.unit)
	page := [2]string{"page", pageAddr}
	var b strings.Builder

	b.WriteString("## " + u.Emoji + " Buy me a " + u.Name + "\n\n")
	for _, q := range []int64{1, 3, 5} {
		label := u.Emoji + " ×" + strconv.FormatInt(q, 10) + " · " + gnot(q*p.price) + " GNOT"
		b.WriteString(button(label, txLink("Tip", [][2]string{page, {"message", ""}}, q*p.price)) + " ")
	}
	b.WriteString("\n\n1 " + u.Name + " = " + gnot(p.price) + " GNOT · straight to the owner's wallet · 0% Noren fee\n\n")
	if st.site != "" {
		b.WriteString("New to wallets? [Open this page on Noren](" + st.site + "/" + pageAddr + ") for a simpler way to tip.\n\n")
	}
	if st.pendingSite != "" && len(p.paidLinks) > 0 {
		b.WriteString("> [!WARNING]\n> The Noren site address for paid links changes to " + noren.Text(st.pendingSite) + " at block " + i64(st.siteAt) + ".\n\n")
	}

	if g := currentGoal(p); g != nil && g.state != goalWithdrawn {
		status := goalStatus(g)
		b.WriteString("### 🎯 " + g.title + "\n\n")
		line := bar(g.raised, g.target) + " **" + gnot(g.raised) + "** / " + gnot(g.target) + " GNOT"
		if acceptsPledges(g) {
			line += " · " + blocksLeft(g.deadline)
		}
		b.WriteString(line + "\n\n")
		b.WriteString(plural(g.backers, "backer", "backers") + " · largest pledge " + gnot(g.largest) + " GNOT\n\n")
		switch status {
		case goalOpen, "succeeded":
			if acceptsPledges(g) {
				// The pledge names this goal, so it can never land on another one.
				b.WriteString(button("Pledge "+gnot(p.price)+" GNOT", txLink("Pledge", [][2]string{page, {"goalID", strconv.Itoa(g.id)}, {"message", ""}}, p.price)) + "\n\n")
				b.WriteString("All-or-nothing: if the goal is missed, every backer can take their pledge back.\n\n")
			} else {
				b.WriteString("This goal reached its target and is waiting for the owner to withdraw it.\n\n")
			}
		case "failed", goalCancelled, "unclaimed":
			closedGoal(&b, g, page)
		}
	}
	// Earlier goals whose backers still have pledges to take back.
	for _, id := range p.settling {
		g := goalOf(p, id)
		if g == nil {
			continue
		}
		b.WriteString("### 🎯 " + g.title + " (earlier goal)\n\n")
		b.WriteString(bar(g.raised, g.target) + " **" + gnot(g.raised) + "** / " + gnot(g.target) + " GNOT\n\n")
		closedGoal(&b, g, page)
	}

	if ws := wishViews(p); len(ws) > 0 {
		b.WriteString("### 🎁 Wishlist\n\n")
		for _, w := range ws {
			b.WriteString("- " + w.Name + " · " + bar(w.CoveredUgnot, w.CostUgnot) + " " + gnot(w.CoveredUgnot) + " / " + gnot(w.CostUgnot) + " GNOT\n")
		}
		b.WriteString("\n")
	}

	if len(p.paidLinks) > 0 {
		b.WriteString("### 🔒 Paid links\n\n")
		// Unlocking happens on the Noren site, which checks the link can be
		// delivered before the buyer pays; a bare transaction link here could
		// take payment for a link whose address the site never received.
		for _, l := range p.paidLinks {
			line := "- " + l.label + " · " + gnot(l.price) + " GNOT"
			if st.site != "" {
				line += " " + button("Unlock on Noren", st.site+"/"+pageAddr+"?unlock="+l.id)
			}
			b.WriteString(line + "\n")
		}
		if st.site == "" {
			b.WriteString("\nPaid links are unlocked from the page on the Noren site.\n\n")
		} else {
			b.WriteString("\nYou pay on the Noren site, with your own wallet, and the link opens there.\n\n")
		}
	}

	// The heading's first words are what blocks/v1 recognises; keep them.
	b.WriteString("### 🌸 Recent supporters · " + plural(supporterCount(p), "supporter", "supporters") + " so far\n\n")
	if p.recentLog == "" && supporterCount(p) == 0 {
		b.WriteString("Be the first to buy a " + u.Name + ".\n\n")
	}
	for i, r := range recentsOf(p) {
		if i == 5 {
			break
		}
		what := map[string]string{"tip": "tipped", "pledge": "pledged", "unlock": "unlocked a link,"}[r.kind]
		line := "- " + who(r.fan) + " " + what + " " + gnot(r.ugnot) + " GNOT"
		if r.msg != "" {
			line += " · “" + r.msg + "”"
		}
		b.WriteString(line + "\n")
	}
	b.WriteString("\n")

	for i, k := range reactionKinds {
		b.WriteString(button(reactionEmoji[k]+" "+strconv.Itoa(p.reactions[i]), txLink("React", [][2]string{page, {"kind", k}}, 0)) + " ")
	}
	b.WriteString("\n\n")

	b.WriteString("### 絵馬 Ema wall\n\n")
	shown := 0
	for _, e := range Ema(pageAddr, 10) {
		if e.Hidden {
			continue
		}
		pin := ""
		if e.Pinned {
			pin = "📌 "
		}
		b.WriteString("> " + pin + e.Text + " · " + who(address(e.Fan)) + "\n\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("No wishes yet.\n\n")
	}
	if p.emaSupportersOnly {
		b.WriteString("Only this page's supporters can hang wishes here.\n\n")
	}
	b.WriteString(button("Hang a wish", txLink("HangEma", [][2]string{page, {"text", ""}}, 0)) + "\n")
	return b.String()
}

// SealsOf returns the markdown for the seals fan holds: one per page they support.
func SealsOf(fan string) string {
	pages := SupportedPages(fan)
	if len(pages) == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("### 応援 Seals · " + plural(len(pages), "page", "pages") + " this wallet supports\n\n")
	for _, pg := range pages {
		b.WriteString("- 応援 " + who(address(pg)) + "\n")
	}
	return b.String()
}

// Render shows the hub's own pages: the directory, a page's blocks
// (page/<address>) and a wallet's seals (seals/<address>).
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "page/"):
		addr := path[len("page/"):]
		if !address(addr).IsValid() {
			return notFound()
		}
		return "# Noren page " + who(address(addr)) + "\n\n" + PageBlocks(addr)
	case strings.HasPrefix(path, "card/"):
		addr := path[len("card/"):]
		if !address(addr).IsValid() {
			return notFound()
		}
		if c := Card(addr); c != "" {
			return c
		}
		return notFound()
	case strings.HasPrefix(path, "seals/"):
		addr := path[len("seals/"):]
		if !address(addr).IsValid() {
			return notFound()
		}
		s := SealsOf(addr)
		if s == "" {
			s = "No seals yet."
		}
		return "# Seals of " + who(address(addr)) + "\n\n" + s
	}
	return notFound()
}

func notFound() string {
	return "> [!WARNING]\n> Nothing here. Try the [Noren hub](" + webPath + ").\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 暖簾 Noren hub\n\n")
	b.WriteString("Little pages on gno.land: links, tips, goals and a wall of wishes. Each page lives in its owner's own realm; this hub holds the tips, goals and wishes.\n\n")
	b.WriteString("## Pages on the street\n\n")
	list, _ := Street(0, 30)
	if len(list) == 0 {
		b.WriteString("No pages yet.\n")
	}
	for _, pg := range list {
		b.WriteString("- " + who(address(pg.Owner)) + " · " + plural(pg.Supporters, "supporter", "supporters") + " · [open page](" + webPath + ":page/" + pg.Owner + ")\n")
	}
	return b.String()
}
