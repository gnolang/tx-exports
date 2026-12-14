package pqnotary

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const pageSize = 20

// Render serves "" (latest attestations), "hash/<hex>" (one document) and
// "id/<ID>" (one identity), each paginated with "?page=N".
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i:]
	}
	var b strings.Builder
	switch {
	case route == "":
		b.WriteString("# pqnotary: post-quantum signed attestations\n\n")
		b.WriteString("Each row says: this identity, holding this key, attested this SHA-256 document hash at this ")
		b.WriteString("height. Signatures are checked by [pqid](" + webPath(pqid.RealmPath(), "") + "); anyone may ")
		b.WriteString("submit them. Open `:hash/<hex>` or `:id/<ID>` to see one document or one identity.\n\n")
		writePage(&b, all, query, true)
	case strings.HasPrefix(route, "hash/") && isHash(route[5:]):
		b.WriteString("# Document " + route[5:] + "\n\n")
		writePage(&b, subtree(byHash, route[5:]), query, false)
	case strings.HasPrefix(route, "id/") && pqid.KindOf(route[3:]) != "":
		b.WriteString("# Attestations by " + route[3:] + "\n\n")
		b.WriteString("pqid status: " + pqid.Status(route[3:]) + "\n\n")
		writePage(&b, subtree(byID, route[3:]), query, true)
	default:
		return "# pqnotary\n\nUse `:hash/<64 hex digits>` or `:id/<pqid ID>`.\n" // the path is not echoed
	}
	return b.String()
}

func writePage(b *strings.Builder, t *avl.Tree, query string, newestFirst bool) {
	p := pager.NewPager(t, pageSize, newestFirst)
	p.SizeQueryParam = ""
	page, err := p.GetPageByPath(query)
	if err != nil {
		page = p.GetPage(1)
	}
	if len(page.Items) == 0 {
		b.WriteString("No attestations here.\n")
		return
	}
	b.WriteString("| height | identity (abbreviated; the link has the full ID) | key ID | document | note | attestation |\n|---|---|---|---|---|---|\n")
	for _, it := range page.Items {
		a := it.Value.(*attestation)
		n, _ := strconv.Atoi(it.Key)
		b.WriteString("| " + strconv.FormatInt(a.height, 10) + " | [" + pqid.ShortID(a.id) + "](" + webPath(selfPath, "id/"+a.id) +
			") | `" + a.key + "` | [" + a.hash[:16] + "...](" + webPath(selfPath, "hash/"+a.hash) + ") | " +
			sanitize.TableCell(a.note) + " | " + strconv.Itoa(n) + " |\n")
	}
	b.WriteString("\n" + page.Picker(query) + "\n")
}

func subtree(t *avl.Tree, k string) *avl.Tree {
	if s, ok := t.Get(k).(*avl.Tree); ok {
		return s
	}
	return avl.NewTree()
}

func webPath(realmPath, arg string) string {
	p := realmPath[strings.Index(realmPath, "/"):]
	if arg == "" {
		return p
	}
	return p + ":" + arg
}
