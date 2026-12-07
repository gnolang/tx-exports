package changelog

import (
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
)

type Rec struct{ Seq int; Who, Body, Prev, Hash string }

type Rail struct{ Title, Owner string; Recs []Rec; Sealed int }

var (
	all []*Rail
	key = map[string]*Rail{}
)

func H(seq int, who, body, prev string) string {
	c := strconv.Itoa(seq) + "|" + strconv.Itoa(len(who)) + who + "|" +
		strconv.Itoa(len(body)) + body + "|" + prev
	return hex(sha256.Sum256([]byte(c)))
}

func Open(cur realm, slug, title string) {
	if key[slug] != nil {
		panic("changelog: exists")
	}
	g := &Rail{Title: title, Owner: unsafe.CurrentRealm().Address().String()}
	all = append(all, g)
	key[slug] = g
}

func Attest(cur realm, slug, body string) int {
	g := must(slug)
	prev, seq := "genesis", len(g.Recs)+1
	if seq > 1 {
		prev = g.Recs[seq-2].Hash
	}
	g.Recs = append(g.Recs, Rec{seq, unsafe.CurrentRealm().Address().String(), body, prev, ""})
	g.Recs[seq-1].Hash = H(seq, g.Recs[seq-1].Who, body, prev)
	return seq
}

func Seal(cur realm, slug string) string {
	g := must(slug)
	g.Sealed = len(g.Recs)
	return Head(slug)
}

func Head(slug string) string {
	g := must(slug)
	if len(g.Recs) == 0 {
		return "genesis"
	}
	return g.Recs[len(g.Recs)-1].Hash
}

func Count(slug string) int { return len(must(slug).Recs) }

func Since(slug string) int {
	g := must(slug)
	if g.Sealed == 0 {
		return 0
	}
	return len(g.Recs) - g.Sealed
}

func Verify(slug string) int {
	prev := "genesis"
	for i, r := range must(slug).Recs {
		if r.Prev != prev || H(r.Seq, r.Who, r.Body, r.Prev) != r.Hash {
			return i + 1
		}
		prev = r.Hash
	}
	return 0
}

func Render(path string) string {
	p := strings.Trim(path, "/")
	if p == "" {
		s := "# Changelog\n\nAppend-only change logs.\n\n| rail | title | records |\n| --- | --- | --- |\n"
		for _, g := range all {
			s += "| " + g.Title + " | " + strconv.Itoa(len(g.Recs)) + " |\n"
		}
		return s
	}
	g := must(p)
	s := "# " + g.Title + "\n\n- records: " + strconv.Itoa(len(g.Recs))
	s += "\n- head: `" + Head(p) + "`"
	if b := Verify(p); b > 0 {
		s += "\n- chain: broken at #" + strconv.Itoa(b)
	} else {
		s += "\n- chain: intact"
	}
	s += "\n- sealed at #" + strconv.Itoa(g.Sealed) + ", " + strconv.Itoa(Since(p)) + " since\n\n"
	for _, r := range g.Recs {
		s += "* #" + strconv.Itoa(r.Seq) + " " + strings.ReplaceAll(r.Body, "\n", " ") + "\n"
	}
	return s
}

func must(slug string) *Rail {
	g := key[slug]
	if g == nil {
		panic("changelog: no rail " + slug)
	}
	return g
}

func hex(b [32]byte) string {
	const d = "0123456789abcdef"
	var sb strings.Builder
	for _, v := range b {
		sb.WriteByte(d[v>>4])
		sb.WriteByte(d[v&15])
	}
	return sb.String()
}
