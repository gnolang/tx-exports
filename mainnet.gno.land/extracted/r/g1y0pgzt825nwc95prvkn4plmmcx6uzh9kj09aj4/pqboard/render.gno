package pqboard

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const pageSize = 20

// Render serves the posts, newest first, 20 per page ("?page=N").
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# pqboard: posts signed with post-quantum keys\n\n")
	b.WriteString("Authors need no account: each post is signed by a [pqid](" + gnoweb(pqid.RealmPath()) + ") ")
	b.WriteString("identity and submitted by anyone. One post per identity every " + strconv.Itoa(Cooldown))
	b.WriteString(" blocks, at most " + strconv.Itoa(MaxText) + " bytes. Text is shown as plain text.\n\n")

	p := pager.NewPager(posts, pageSize, true)
	p.SizeQueryParam = ""
	page, err := p.GetPageByPath(path)
	if err != nil {
		page = p.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("No posts here.\n")
		return b.String()
	}
	b.WriteString("| height | author (abbreviated; the link has the full ID) | key ID | text | post |\n|---|---|---|---|---|\n")
	for _, it := range page.Items {
		p := it.Value.(*post)
		n, _ := strconv.Atoi(it.Key)
		b.WriteString("| " + strconv.FormatInt(p.height, 10) + " | [" + pqid.ShortID(p.id) + "](" + gnoweb(pqid.RealmPath()) + ":" +
			p.id + ") | `" + p.key + "` | " + sanitize.TableCell(p.text) + " | " + strconv.Itoa(n) + " |\n")
	}
	b.WriteString("\n`PostMessage(<post>)` returns the exact bytes a post's author signed; the signature is in the ")
	b.WriteString("post's transaction, in the block at its height.\n")
	b.WriteString("\n" + page.Picker(path) + "\n")
	return b.String()
}

func gnoweb(pkgPath string) string { return pkgPath[strings.Index(pkgPath, "/"):] }
