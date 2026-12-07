package attestvault

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
)

type Record struct {
	Seq    int
	Author string
	Body   string
	Prev   string
	Hash   string
	Height int64
}

type Rail struct {
	Slug       string
	Title      string
	Owner      string
	Records    []*Record
	SealedSeq  int
	SealHead   string
	SealHeight int64
}

var (
	rails  []*Rail
	railBy = map[string]*Rail{}
)

const (
	GenesisHash = "genesis"

	maxSlugLen    = 32
	maxTitleLen   = 120
	maxBodyLen    = 280
	maxRails      = 64
	maxRecords    = 400
	renderRecords = 12
)

func Canonical(seq int, author, body, prev string, height int64) string {
	return strconv.Itoa(seq) + "|" +
		strconv.Itoa(len(author)) + "|" + author + "|" +
		strconv.Itoa(len(body)) + "|" + body + "|" +
		strconv.Itoa(len(prev)) + "|" + prev + "|" +
		strconv.FormatInt(height, 10)
}

func HashOf(seq int, author, body, prev string, height int64) string {
	sum := sha256.Sum256([]byte(Canonical(seq, author, body, prev, height)))
	return hexEncode(sum[:])
}

func hexEncode(b []byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, 0, len(b)*2)
	for _, v := range b {
		out = append(out, digits[v>>4], digits[v&0x0f])
	}
	return string(out)
}

func Open(cur realm, slug, title string) {
	open(cur.Previous().Address().String(), slug, title)
}

func open(owner, slug, title string) *Rail {
	if msg := checkSlug(slug); msg != "" {
		panic(msg)
	}
	t := strings.TrimSpace(title)
	if t == "" || len(t) > maxTitleLen {
		panic("attestrail: title must be 1..120 bytes")
	}
	if _, ok := railBy[slug]; ok {
		panic("attestrail: rail already exists: " + slug)
	}
	if len(rails) >= maxRails {
		panic("attestrail: rail cap reached")
	}
	g := &Rail{Slug: slug, Title: t, Owner: owner, SealedSeq: -1}
	rails = append(rails, g)
	railBy[slug] = g
	return g
}

func Attest(cur realm, slug, body string) int {
	return attest(mustRail(slug), cur.Previous().Address().String(), body, runtime.ChainHeight())
}

func attest(g *Rail, author, body string, height int64) int {
	b := strings.TrimSpace(body)
	if b == "" {
		panic("attestrail: body must not be empty")
	}
	if len(b) > maxBodyLen {
		panic("attestrail: body must be at most 280 bytes")
	}
	if len(g.Records) >= maxRecords {
		panic("attestrail: record cap reached")
	}
	n := len(g.Records)
	if n > 0 && height < g.Records[n-1].Height {
		panic("attestrail: block height must not go backwards on this rail")
	}
	prev := GenesisHash
	if n > 0 {
		prev = g.Records[n-1].Hash
	}
	rec := &Record{Seq: n + 1, Author: author, Body: b, Prev: prev, Height: height}
	rec.Hash = HashOf(rec.Seq, rec.Author, rec.Body, rec.Prev, rec.Height)
	g.Records = append(g.Records, rec)
	return rec.Seq
}

func Seal(cur realm, slug string) string {
	return seal(mustRail(slug), cur.Previous().Address().String(), runtime.ChainHeight())
}

func seal(g *Rail, caller string, height int64) string {
	if caller != g.Owner {
		panic("attestrail: only the rail owner can seal")
	}
	if len(g.Records) == 0 {
		panic("attestrail: cannot seal an empty rail")
	}
	g.SealedSeq = len(g.Records)
	g.SealHead = g.Records[len(g.Records)-1].Hash
	g.SealHeight = height
	return g.SealHead
}

func Records(slug string) []Record {
	g := mustRail(slug)
	out := make([]Record, 0, len(g.Records))
	for _, r := range g.Records {
		out = append(out, *r)
	}
	return out
}

func RecordCount(slug string) int { return len(mustRail(slug).Records) }

func Head(slug string) string {
	g := mustRail(slug)
	if len(g.Records) == 0 {
		return GenesisHash
	}
	return g.Records[len(g.Records)-1].Hash
}

func HashAt(slug string, seq int) string {
	g := mustRail(slug)
	if seq < 1 || seq > len(g.Records) {
		panic("attestrail: no such sequence: " + strconv.Itoa(seq))
	}
	prev := GenesisHash
	var out string
	for i := 0; i < seq; i++ {
		r := g.Records[i]
		out = HashOf(i+1, r.Author, r.Body, prev, r.Height)
		prev = out
	}
	return out
}

func Verify(slug string) (int, int) {
	return verify(Records(slug))
}

func verify(recs []Record) (int, int) {
	prev := GenesisHash
	for i := range recs {
		r := recs[i]
		if r.Seq != i+1 {
			return i, i + 1
		}
		if r.Prev != prev {
			return i, i + 1
		}
		h := HashOf(r.Seq, r.Author, r.Body, r.Prev, r.Height)
		if h != r.Hash {
			return i, i + 1
		}
		prev = r.Hash
	}
	return len(recs), -1
}

func SealStatus(slug string) (int, bool) {
	g := mustRail(slug)
	if g.SealedSeq < 0 {
		return -1, true
	}
	if len(g.Records) < g.SealedSeq {
		return g.SealedSeq, false
	}
	if g.Records[g.SealedSeq-1].Hash != g.SealHead {
		return g.SealedSeq, false
	}
	if HashAt(g.Slug, g.SealedSeq) != g.SealHead {
		return g.SealedSeq, false
	}
	return g.SealedSeq, true
}

func AppendedSinceSeal(slug string) int {
	g := mustRail(slug)
	if g.SealedSeq < 0 {
		return 0
	}
	return len(g.Records) - g.SealedSeq
}

func AuthorCount(slug string) int {
	g := mustRail(slug)
	seen := map[string]bool{}
	for _, r := range g.Records {
		seen[r.Author] = true
	}
	return len(seen)
}

func RailCount() int { return len(rails) }

func Title(slug string) string { return mustRail(slug).Title }

func Render(path string) string {
	var b strings.Builder
	p := strings.Trim(path, "/")
	if p == "" {
		b.WriteString("# AttestRail\n\n")
		b.WriteString("An append-only record chain where **each entry commits to the one before it**: ")
		b.WriteString("every record hashes its predecessor's hash together with its own author, body, ")
		b.WriteString("sequence number and block height. Editing any field breaks the link at that index, ")
		b.WriteString("and `Verify` names the first index that broke.\n\n")
		b.WriteString("```\nOpen(cur realm, slug, title string)\n")
		b.WriteString("Attest(cur realm, slug, body string) int\n")
		b.WriteString("Seal(cur realm, slug string) string\n")
		b.WriteString("Verify(slug string) (int, int)\n")
		b.WriteString("HashAt(slug string, seq int) string\n```\n\n")
		if len(rails) == 0 {
			b.WriteString("_No rails yet._\n")
			return b.String()
		}
		b.WriteString("| Rail | Title | Records | Sealed at | Appended since seal | Head |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, g := range rails {
			sealed := "—"
			if g.SealedSeq >= 0 {
				sealed = strconv.Itoa(g.SealedSeq)
			}
			b.WriteString("| [" + g.Slug + "](/r/" + curPath() + "/" + g.Slug + ") | " +
				safe(g.Title) + " | " + strconv.Itoa(len(g.Records)) + " | " + sealed + " | " +
				strconv.Itoa(AppendedSinceSeal(g.Slug)) + " | `" + short(Head(g.Slug)) + "` |\n")
		}
		return b.String()
	}

	g, ok := railBy[p]
	if !ok {
		return "# AttestRail\n\n_No such rail: " + safe(p) + "_\n"
	}
	checked, bad := verify(Records(g.Slug))
	sealedSeq, sealOK := SealStatus(g.Slug)

	b.WriteString("# " + safe(g.Title) + "\n\n")
	b.WriteString("- **Rail:** `" + g.Slug + "`\n")
	b.WriteString("- **Owner (sealer):** `" + g.Owner + "`\n")
	b.WriteString("- **Records:** " + strconv.Itoa(len(g.Records)) + "\n")
	b.WriteString("- **Head hash:** `" + Head(g.Slug) + "`\n")
	if bad < 0 {
		b.WriteString("- **Chain check:** " + strconv.Itoa(checked) + " links verified, first break: none\n")
	} else {
		b.WriteString("- **Chain check:** first break at record #" + strconv.Itoa(bad) + "\n")
	}
	if sealedSeq < 0 {
		b.WriteString("- **Seal:** not sealed\n")
	} else if sealOK {
		b.WriteString("- **Seal:** seq " + strconv.Itoa(sealedSeq) + " at height " +
			strconv.FormatInt(g.SealHeight, 10) + ", prefix intact, " +
			strconv.Itoa(AppendedSinceSeal(g.Slug)) + " appended after it\n")
	} else {
		b.WriteString("- **Seal:** seq " + strconv.Itoa(sealedSeq) + " NO LONGER MATCHES the rail\n")
	}

	b.WriteString("\n## Records\n\n")
	if len(g.Records) == 0 {
		b.WriteString("_Empty rail._\n")
		return b.String()
	}
	b.WriteString("| Seq | Author | Height | Body | Prev | Hash |\n| --- | --- | --- | --- | --- | --- |\n")
	first := 0
	if len(g.Records) > renderRecords {
		first = len(g.Records) - renderRecords
	}
	for i := first; i < len(g.Records); i++ {
		r := g.Records[i]
		b.WriteString("| " + strconv.Itoa(r.Seq) + " | `" + short(r.Author) + "` | " +
			strconv.FormatInt(r.Height, 10) + " | " + safe(r.Body) + " | `" + short(r.Prev) +
			"` | `" + short(r.Hash) + "` |\n")
	}
	return b.String()
}

func mustRail(slug string) *Rail {
	g, ok := railBy[slug]
	if !ok {
		panic("attestrail: no such rail: " + slug)
	}
	return g
}

func checkSlug(slug string) string {
	s := strings.TrimSpace(slug)
	if s == "" {
		return "attestrail: slug must not be empty"
	}
	if len(s) > maxSlugLen {
		return "attestrail: slug must be at most 32 bytes"
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'
		if !ok {
			return "attestrail: slug may only contain a-z, 0-9, '-' and '_': " + s
		}
	}
	return ""
}

func safe(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	if len(s) > 160 {
		s = s[:157] + "..."
	}
	return s
}

func short(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:8] + "…" + h[len(h)-4:]
}

func curPath() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/r/")
}
