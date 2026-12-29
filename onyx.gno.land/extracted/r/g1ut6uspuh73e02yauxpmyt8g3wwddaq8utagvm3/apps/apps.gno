// Realm apps keeps the public page of applications: a name, a description, an icon and the address where people open it.
// Any realm can have a page, whether it can be sold or not.
//
// # Who writes a page
//
// [Controller] decides, and is asked at every write. For an application with a deed in r/deeds it is the deed's owner. For any other
// it is whoever controls the namespace that it was published under: the g1 address in its path, or the address that
// r/sys/users currently resolves the name to. Nobody else can write or remove a page. There is no administrator.
//
// # When an application changes hands
//
// The page follows the application, but what the last owner wrote does not speak for the new one. A page is CURRENT only while
// the one who saved it is still in control. When it is not, [JSON] and [Render] show nothing of it but the name, the
// category and the icon, until the new owner saves the page. While a deed is consigned, for example
// to a marketplace, nobody can write: a buyer sees the page they decided on.
//
// # What this realm does not prove
//
// Everything on a page is a claim of its author. This realm cannot see whether a package exists at the path, whether an address
// is safe to open, or whether a name belongs to somebody else. Clients show the path beside the name.
package apps

import (
	"chain"
	"chain/runtime"
	"encoding/base64"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
	"gno.land/r/sys/users"
)

// Limits, in characters.
const (
	MaxName  = 40
	MaxLine  = 80
	MaxAbout = 2_000
	MaxNews  = 500
	MaxURI   = 300
	MaxPath  = 200

	MaxIcon     = 8 << 10 // bytes of PNG
	MaxIconSide = 256     // pixels

	PageLimit   = 50
	RenderLimit = 30
)

// Categories, as in the manifest format of Nile.
const Categories = "finance games governance identity infrastructure marketplace social tools other"

type page struct {
	n              int64 // position in order
	path           string
	author         address
	epoch          int64 // of the deed when saved; 0 without a deed
	name, line     string
	about, news    string
	category       string
	url            string // where to open it
	next           string // path of a newer version
	docURI, docSHA string // the full offer
	first, changed int64
	removed        bool // its place is kept, so that nobody becomes the newest again and again
}

// The trees are small ones of 8 to a leaf: whoever fills a leaf pays for the next one.
var (
	pages = bptree.NewBPTreeN(8) // path -> *page
	order = bptree.NewBPTreeN(8) // position -> path; a new page comes last
	icons = bptree.NewBPTreeN(8) // path -> base64 of a PNG
	total int64                  // pages ever made
)

// Controller returns who controls the application at path, or "" if nobody can be named. Panics if path is not the path of a realm.
func Controller(path string) address {
	if deeds.Has(path) {
		return deeds.Owner(path)
	}
	ns := namespace(path)
	if a := address(ns); a.IsValid() {
		return a
	}
	data, current := users.ResolveName(ns)
	if data == nil || !current || data.IsDeleted() {
		return ""
	}
	return data.Addr()
}

// Save makes or replaces the page of the application at path. Controller only, and not while its deed is consigned.
//
//   - name and line (one line) are required; about and news may have several lines or be empty.
//   - category is one of [Categories].
//   - url is where people open it: https://, or empty.
//   - next is the path of a newer version, or empty.
//   - docURI and docSHA are the address and the SHA-256 of the full offer, or both empty.
func Save(cur realm, path, name, line, about, category, url, news, next, docURI, docSHA string) {
	who := assertController(cur, path)
	CheckText("name", name, 1, MaxName, false)
	if !hasLetter(name) {
		panic("name needs a letter or a digit")
	}
	CheckText("line", line, 1, MaxLine, false)
	CheckText("about", about, 0, MaxAbout, true)
	CheckText("news", news, 0, MaxNews, true)
	if strings.Contains(category, " ") || !strings.Contains(" "+Categories+" ", " "+category+" ") {
		panic("category must be one of: " + Categories)
	}
	if url != "" {
		assertURI("url", url, "https://")
	}
	if next != "" {
		namespace(next)
		if next == path {
			panic("next must be another application")
		}
	}
	if docURI != "" || docSHA != "" {
		assertDocument(docURI, docSHA)
	}

	p, _ := pages.Get(path).(*page)
	if p == nil {
		p = &page{n: total, path: path, first: runtime.ChainHeight(), removed: true}
		total++
		pages.Set(path, p)
	}
	if p.removed {
		p.removed = false
		order.Set(pad(p.n), path)
	}
	p.author, p.epoch, p.changed = who, epochOf(path), runtime.ChainHeight()
	p.name, p.line, p.about, p.news, p.category = name, line, about, news, category
	p.url, p.next, p.docURI, p.docSHA = url, next, docURI, docSHA
	chain.Emit("PageSaved", "path", path, "by", who.String())
}

// SetIcon stores a square or other small PNG, in base64, or removes it if icon is empty. The page must exist. Controller only,
// and not while the deed is consigned.
func SetIcon(cur realm, path, icon string) {
	assertController(cur, path)
	if !Has(path) {
		panic("save the page first")
	}
	if icon == "" {
		icons.Remove(path)
	} else {
		assertPNG(icon)
		icons.Set(path, icon)
	}
	chain.Emit("IconSet", "path", path)
}

// Remove takes the page and its icon away. If it is saved again, it is at its old place in [List]. Controller only, and not while
// the deed is consigned.
func Remove(cur realm, path string) {
	assertController(cur, path)
	p := find(path)
	if p == nil {
		panic("there is no page for " + path)
	}
	*p = page{n: p.n, path: path, first: p.first, removed: true}
	order.Remove(pad(p.n))
	icons.Remove(path)
	chain.Emit("PageRemoved", "path", path)
}

// --- views ---

func Has(path string) bool    { return find(path) != nil }
func Count() int              { return order.Size() }
func Icon(path string) string { s, _ := icons.Get(path).(string); return s }

// Current reports whether the one who saved the page still controls the application.
func Current(path string) bool {
	p := find(path)
	return p != nil && p.current()
}

func (p *page) current() bool { return p.epoch == epochOf(p.path) && p.author == Controller(p.path) }

// List returns at most limit pages, up to [PageLimit], the newest first, after skipping offset: one JSON object per line, as [JSON] but without
// about and news.
// Newest means first published: saving a page again does not move it.
func List(offset, limit int) string {
	if offset < 0 || limit < 1 || limit > PageLimit {
		panic("offset must not be negative and limit must be 1.." + strconv.Itoa(PageLimit))
	}
	var out []string
	order.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, find(v.(string)).json(false))
		return false
	})
	return strings.Join(out, "\n")
}

// JSON returns one page as a JSON object. If the page is not current, its texts and addresses are empty.
func JSON(path string) string {
	p := find(path)
	if p == nil {
		panic("there is no page for " + path)
	}
	return p.json(true)
}

func (p *page) json(long bool) string {
	on := p.current()
	line, about, news, url, next, docURI, docSHA := "", "", "", "", "", "", ""
	if on {
		line, about, news, url, next, docURI, docSHA = p.line, p.about, p.news, p.url, p.next, p.docURI, p.docSHA
	}
	texts := ""
	if long {
		texts = `,"about":` + JSONString(about) + `,"news":` + JSONString(news)
	}
	return `{"path":` + JSONString(p.path) + `,"author":"` + p.author.String() + `","controller":"` + Controller(p.path).String() +
		`","current":` + strconv.FormatBool(on) + `,"epoch":` + itoa(p.epoch) + `,"name":` + JSONString(p.name) +
		`,"line":` + JSONString(line) + texts +
		`,"category":"` + p.category + `","url":` + JSONString(url) + `,"next":` + JSONString(next) +
		`,"docURI":` + JSONString(docURI) + `,"docSHA":"` + docSHA + `","icon":` + strconv.FormatBool(icons.Has(p.path)) +
		`,"first":` + itoa(p.first) + `,"changed":` + itoa(p.changed) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// Render lists the newest pages, or shows the one of an application if path is its path.
func Render(path string) string {
	if path == "" {
		out := "# Apps\n\nPages of applications, written by whoever controls them. Nobody checks what they say.\n\nPages: " + strconv.Itoa(Count()) + "\n\n"
		order.ReverseIterateByOffset(0, RenderLimit, func(_ string, v any) bool {
			p := find(v.(string))
			out += "- **" + sanitize.InlineText(p.name) + "** (" + sanitize.InlineText(p.path) + ")\n"
			return false
		})
		return out
	}
	p := find(path)
	if p == nil {
		return "there is no page for this path\n"
	}
	out := "# " + sanitize.InlineText(p.name) + "\n\n- application: " + sanitize.InlineText(p.path) +
		"\n- category: " + p.category + "\n- written by: " + p.author.String() + "\n"
	if !p.current() {
		return out + "\nThe application has changed hands since. Its new owner has not written this page yet.\n"
	}
	if p.url != "" {
		out += "- open it: " + sanitize.InlineText(p.url) + "\n"
	}
	if p.next != "" {
		out += "- newer version: " + sanitize.InlineText(p.next) + "\n"
	}
	out += "\n**" + sanitize.InlineText(p.line) + "**\n\n" + sanitize.Block(p.about) + "\n"
	if p.news != "" {
		out += "\n## What is new\n\n" + sanitize.Block(p.news) + "\n"
	}
	return out
}

// --- shared with the other realms of the store ---

// CheckText panics unless s is min..max characters of clean text: valid UTF-8 without control characters, without signs that
// are invisible or change the direction of writing, and without space around it. Line breaks are allowed if lines is true. The signs that join or
// style emoji are allowed where they can do that, and not after a plain letter, where nobody would see them.
func CheckText(what, s string, min, max int, lines bool) {
	if len(s) > 4*max || !utf8.ValidString(s) || utf8.RuneCountInString(s) < min || utf8.RuneCountInString(s) > max {
		panic(what + " must be " + strconv.Itoa(min) + ".." + strconv.Itoa(max) + " characters")
	}
	if strings.TrimSpace(s) != s {
		panic(what + " must not begin or end with space")
	}
	last, key := rune(0), false // key is true after a digit and the sign that styles it, where only the sign of a key can follow
	for _, r := range s {
		if last == 0x200d && r < 0x80 || key && r != 0x20e3 {
			panic(what + " contains a character that is not allowed")
		}
		before := last
		last = r
		switch {
		case r == '\n' && lines:
		case r == 0x200d && isSign(before): // joins two signs
		case r >= 0xfe00 && r <= 0xfe0f && isSign(before) && !(before >= 0xfe00 && before <= 0xfe0f): // style of a sign
		case r == 0xfe0f && (before >= '0' && before <= '9' || before == '#' || before == '*'):
			key = true
			continue
		case r < ' ', r >= 0x7f && r < 0xa0, // control
			r == 0xad, r == 0x34f, r == 0x61c, r == 0x115f, r == 0x1160, r == 0x17b4, r == 0x17b5, r >= 0x180b && r <= 0x180f, // invisible
			r >= 0x200b && r <= 0x200f, r == 0x2800, r == 0x3164, r == 0xffa0, r >= 0xfe00 && r <= 0xfe0f,
			r >= 0x2028 && r <= 0x202e, r >= 0x2060 && r <= 0x206f, // separators and direction
			r >= 0xe000 && r <= 0xf8ff, r == 0xfeff, r >= 0xfff0 && r <= 0xffff, r >= 0xe0000: // private and special
			panic(what + " contains a character that is not allowed")
		}
		key = false
	}
	if last == 0x200d || key {
		panic(what + " contains a character that is not allowed")
	}
}

// isSign says whether r is an emoji or a mark, after which a sign that joins or styles can be seen.
func isSign(r rune) bool { return r >= 0x80 && r != 0x200d && !unicode.IsLetter(r) }

// JSONString writes text that passed [CheckText] as a JSON string.
func JSONString(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return `"` + strings.ReplaceAll(s, "\n", `\n`) + `"`
}

// --- internals ---

func find(path string) *page {
	p, _ := pages.Get(path).(*page)
	if p == nil || p.removed {
		return nil
	}
	return p
}

func epochOf(path string) int64 {
	if !deeds.Has(path) {
		return 0
	}
	return deeds.Epoch(path)
}

func assertController(cur realm, path string) address {
	who := cur.Previous().Address()
	if c := Controller(path); c == "" || who != c {
		panic("only whoever controls the application")
	}
	if deeds.Has(path) {
		if _, _, _, live := deeds.Consignment(path); live {
			panic("the application is locked for a sale")
		}
	}
	return who
}

// namespace checks the form of a realm's path and returns its first element.
func namespace(path string) string {
	const domain = "gno.land/r/"
	if len(path) > MaxPath || !strings.HasPrefix(path, domain) {
		panic("not the path of an application")
	}
	parts := strings.Split(path[len(domain):], "/")
	if len(parts) < 2 {
		panic("not the path of an application")
	}
	for _, p := range parts {
		if p == "" {
			panic("not the path of an application")
		}
		for _, c := range p {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
				panic("not the path of an application")
			}
		}
	}
	return parts[0]
}

func hasLetter(s string) bool {
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			return true
		}
	}
	return false
}

func assertURI(what, uri string, schemes ...string) {
	ok := false
	for _, s := range schemes {
		ok = ok || strings.HasPrefix(uri, s) && len(uri) > len(s)
	}
	if !ok || len(uri) > MaxURI {
		panic(what + " must begin with " + strings.Join(schemes, " or ") + " and have at most " + strconv.Itoa(MaxURI) + " bytes")
	}
	for i := 0; i < len(uri); i++ {
		if c := uri[i]; c <= ' ' || c > '~' || strings.IndexByte("\"'<>()[]\\`|", c) >= 0 {
			panic(what + " contains a character that is not allowed")
		}
	}
}

func assertDocument(uri, sha string) {
	assertURI("docURI", uri, "gno.land/", "https://", "ipfs://")
	if len(sha) != 64 {
		panic("docSHA must be 64 lowercase hex characters")
	}
	for i := 0; i < len(sha); i++ {
		if c := sha[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("docSHA must be 64 lowercase hex characters")
		}
	}
}

// base64Signs has a 1 for each sign of base64.
var base64Signs = func() (t [256]byte) {
	for _, c := range []byte("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/") {
		t[c] = 1
	}
	return t
}()

// assertPNG checks every sign but decodes only the head, because decoding costs a lot of gas. A small file can claim a huge
// picture, which would hurt whoever opens it, so the size it claims is limited too.
func assertPNG(icon string) {
	body := strings.TrimSuffix(strings.TrimSuffix(icon, "="), "=")
	size := len(icon)/4*3 - (len(icon) - len(body))
	if len(icon)%4 != 0 {
		panic("the icon must be in base64")
	}
	if size > MaxIcon {
		panic("the icon must have at most " + strconv.Itoa(MaxIcon) + " bytes")
	}
	for _, c := range []byte(body) {
		if base64Signs[c] == 0 {
			panic("the icon must be in base64")
		}
	}
	if size < 45 { // no PNG is smaller
		panic("the icon must be a PNG")
	}
	b, err := base64.StdEncoding.DecodeString(icon[:32])
	if err != nil || string(b[:16]) != "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" {
		panic("the icon must be a PNG")
	}
	for _, i := range []int{16, 20} {
		side := int64(b[i])<<24 | int64(b[i+1])<<16 | int64(b[i+2])<<8 | int64(b[i+3])
		if side < 1 || side > MaxIconSide {
			panic("the icon must be at most " + strconv.Itoa(MaxIconSide) + " pixels wide and high")
		}
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
