package vault

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
)

func caller() string { return unsafe.CurrentRealm().Address().String() }
func chainHeight() int64 { return runtime.ChainHeight() }
func pkgPath() string { return unsafe.CurrentRealm().PkgPath() }
func itoa(n int) string { return strconv.Itoa(n) }
func ltoa(n int64) string { return strconv.FormatInt(n, 10) }
func trim(s, cut string) string { return strings.Trim(s, cut) }
func replace(s, a, b string) string { return strings.ReplaceAll(s, a, b) }
func hex(b [32]byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, 64)
	for i, v := range b {
		out[i*2] = d[v>>4]
		out[i*2+1] = d[v&0x0f]
	}
	return string(out)
}

package vault

type Record struct {
	Seq    int
	Author string
	Body   string
	Prev   string
	Hash   string
	Height int64
}

type Rail struct {
	Slug    string
	Title   string
	Owner   string
	Records []Record
	Sealed  int
	SealAt  string
	SealHt  int64
}

var (
	rails []*Rail
	byKey = map[string]*Rail{}
)

func HashOf(seq int, author, body, prev string, height int64) string {
	c := itoa(seq) + "|" + itoa(len(author)) + "|" + author + "|" +
		itoa(len(body)) + "|" + body + "|" + prev + "|" + ltoa(height)
	return hex(sha256.Sum256([]byte(c)))
}

func Open(slug, title string) {
	checkSlug(slug)
	if _, ok := byKey[slug]; ok {
		panic("vault: rail exists: " + slug)
	}
	g := &Rail{Slug: slug, Title: title, Owner: caller()}
	rails = append(rails, g)
	byKey[slug] = g
}

func Attest(slug, body string) int {
	g := must(slug)
	prev := "genesis"
	if n := len(g.Records); n > 0 {
		prev = g.Records[n-1].Hash
	}
	seq := len(g.Records) + 1
	r := Record{Seq: seq, Author: caller(), Body: body, Prev: prev,
		Height: chainHeight()}
	r.Hash = HashOf(seq, r.Author, r.Body, prev, r.Height)
	g.Records = append(g.Records, r)
	return seq
}

func Seal(slug string) string {
	g := must(slug)
	g.Sealed = len(g.Records)
	g.SealAt = Head(slug)
	g.SealHt = chainHeight()
	return g.SealAt
}

func Head(slug string) string {
	g := must(slug)
	if len(g.Records) == 0 {
		return "genesis"
	}
	return g.Records[len(g.Records)-1].Hash
}

func RecordCount(slug string) int { return len(must(slug).Records) }

func Verify(slug string) (int, int) {
	g := must(slug)
	prev := "genesis"
	for i, r := range g.Records {
		if r.Prev != prev || HashOf(r.Seq, r.Author, r.Body, r.Prev, r.Height) != r.Hash {
			return i + 1, len(g.Records)
		}
		prev = r.Hash
	}
	return 0, len(g.Records)
}

func AppendedSinceSeal(slug string) int {
	g := must(slug)
	if g.Sealed == 0 {
		return 0
	}
	return len(g.Records) - g.Sealed
}

func Render(path string) string {
	p := trim(path, "/")
	if p == "" {
		return index()
	}
	g := must(p)
	broken, total := Verify(p)
	s := "# " + g.Title + "\n\n- **Records:** " + itoa(total) + "\n"
	s += "- **Head:** `" + Head(p) + "`\n"
	if broken == 0 {
		s += "- **Chain check:** " + itoa(total) + " links verified\n"
	} else {
		s += "- **Chain check:** first break at #" + itoa(broken) + "\n"
	}
	if g.Sealed > 0 {
		s += "- **Sealed:** #" + itoa(g.Sealed) + " at height " + ltoa(g.SealHt)
		s += ", " + itoa(AppendedSinceSeal(p)) + " appended since\n"
	} else {
		s += "- **Sealed:** never\n"
	}
	s += "\n| # | author | body | hash |\n| --- | --- | --- | --- |\n"
	for _, r := range g.Records {
		s += "| " + itoa(r.Seq) + " | `" + short(r.Author) + "` | " +
			safe(r.Body) + " | `" + short(r.Hash) + "` |\n"
	}
	return s
}

func index() string {
	s := "# Vault\n\nAppend-only, sealed change logs.\n\n| rail | title | records | head |\n| --- | --- | --- | --- |\n"
	for _, g := range rails {
		s += "| [" + g.Slug + "](/r/" + pkgPath() + ":" + g.Slug + ") | " + safe(g.Title) +
			" | " + itoa(len(g.Records)) + " | `" + short(Head(g.Slug)) + "` |\n"
	}
	return s
}

func must(slug string) *Rail {
	g, ok := byKey[slug]
	if !ok {
		panic("vault: no such rail: " + slug)
	}
	return g
}

func checkSlug(s string) {
	if len(s) == 0 || len(s) > 32 {
		panic("vault: slug must be 1..32 chars")
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			panic("vault: slug is lowercase letters, digits and dashes")
		}
	}
}

func safe(s string) string {
	s = replace(s, "|", "\\|")
	return replace(s, "\n", " ")
}

func short(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}
