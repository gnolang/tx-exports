package guestbook

import (
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
)

const (
	// pageSize also bounds how many entries one Render reads, so a page
	// costs the same gas however many entries the guestbook holds.
	pageSize = 20
	realmURL = "/r/nym-mugam001/guestbook/v1"
)

// signForm follows gnoweb's form grammar: the opening tag, one self-closing
// field, and the closing tag, each alone on its line and outside any list or
// quote. gnoweb exec forms cannot attach coins, so this form signs without
// a tip.
const signForm = `## Sign

<gno-form exec="Sign">
<gno-input name="message" placeholder="Your message" description="1 to 280 characters, on one line. This form signs without a tip." required="true" />
</gno-form>

`

const notFound = "# Not found\n\nThis guestbook has no page at that address. [Go to the guestbook](" + realmURL + ")\n"

// Render shows the guestbook as markdown. The path is "" or "page/N" for
// page N of the entries, newest first, 20 to a page, counting from 1. Any
// other path, or a page past the last one, renders a short not-found page.
//
// Every message passes through escapeText, so no message can form a link,
// image, heading, HTML, code span, table, math, mention or gno-form.
func Render(path string) string {
	page, ok := parsePage(path)
	if !ok {
		return notFound
	}
	count := entries.Size()
	pages := (count + pageSize - 1) / pageSize
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		return notFound
	}

	var b strings.Builder
	b.WriteString("# Guestbook\n\n")
	b.WriteString("Anyone can sign with a message of up to 280 characters. Send GNOT with your Sign call to tip the owner; tips wait here until the owner withdraws them.\n\n")
	b.WriteString("**" + entriesLabel(count) + "** and **" + formatGNOT(unwithdrawn) + " GNOT** in tips waiting for the owner.\n\n")
	b.WriteString(signForm)
	b.WriteString("## Entries\n\n")
	if count == 0 {
		b.WriteString("No entries yet. Be the first to sign.\n")
		return b.String()
	}
	writeEntries(&b, page)
	writePageLinks(&b, page, pages)
	return b.String()
}

// parsePage reads "" as page 1 and "page/N" as page N, where N is 1 to 9
// digits with no sign and no leading zero. Anything else, a query string
// included, is not a page.
func parsePage(path string) (int, bool) {
	if path == "" {
		return 1, true
	}
	const prefix = "page/"
	if !strings.HasPrefix(path, prefix) {
		return 0, false
	}
	digits := path[len(prefix):]
	if digits == "" || len(digits) > 9 || digits[0] == '0' {
		return 0, false
	}
	n := 0
	for i := 0; i < len(digits); i++ {
		c := digits[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		n = n*10 + int(c-'0')
	}
	return n, true
}

func writeEntries(b *strings.Builder, page int) {
	entries.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(key string, v any) bool {
		id, _ := seqid.FromBinary(key)
		e := v.(*entry)
		author := e.author.String()
		b.WriteString("- **" + strconv.Itoa(int(id)) + ".** [" + author + "](/u/" + author + ") at block " + strconv.FormatInt(e.height, 10))
		if e.tip > 0 {
			b.WriteString(", tip " + formatGNOT(e.tip) + " GNOT")
		}
		b.WriteString(": " + escapeText(e.message) + "\n")
		return false
	})
}

func writePageLinks(b *strings.Builder, page, pages int) {
	if pages == 1 {
		return
	}
	b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ".")
	if page > 1 {
		b.WriteString(" [Previous page](" + realmURL + ":page/" + strconv.Itoa(page-1) + ")")
	}
	if page < pages {
		b.WriteString(" [Next page](" + realmURL + ":page/" + strconv.Itoa(page+1) + ")")
	}
	b.WriteString("\n")
}

func entriesLabel(count int) string {
	if count == 1 {
		return "1 entry"
	}
	return strconv.Itoa(count) + " entries"
}

// formatGNOT writes an ugnot amount as GNOT, exactly: 1 GNOT is 1,000,000
// ugnot, and trailing zeros after the point are dropped.
func formatGNOT(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1000000, 10)
	frac := ugnot % 1000000
	if frac == 0 {
		return whole
	}
	digits := strconv.FormatInt(frac, 10)
	digits = strings.Repeat("0", 6-len(digits)) + digits
	return whole + "." + strings.TrimRight(digits, "0")
}

// escapeText makes a message inert in gnoweb markdown. Two rules, each tied
// to how gnoweb's parser starts a construct:
//
//   - Every ASCII punctuation character gets a backslash. These are exactly
//     the characters CommonMark lets a backslash escape, and an escaped one
//     triggers no parser: no link, image, emphasis, heading, quote, list,
//     table cell, code span, HTML, character reference, footnote, math ($
//     and \\(), mention (@) or gno tag (<gno-...>).
//   - A "g1" at the start or after a space has its "g" written as &#103;.
//     gnoweb's mention parser (gnoweb/markdown/ext_mentions.go at v1.8.1)
//     turns a g1 address into a profile link when it follows a space or
//     starts a run of text, and a letter cannot be backslash-escaped. With
//     every punctuation character escaped, no other markdown element can end
//     inside a message, so a run of text never starts mid-message. Any "g1"
//     there is escaped, whatever follows, so the rule needs no copy of the
//     parser's length and checksum tests. Every other "g" stays as typed.
//     The reference displays as "g".
//
// Why two rules are enough, read from gno v1.8.1 (gno.land/pkg/gnoweb) and
// the goldmark v1.8.2 it pins:
//
//   - Every inline parser on a realm page triggers on ASCII punctuation,
//     except the mention parser, which also triggers on a space and on the
//     first byte of a run of text. The "g1" rule covers it. The parsers are
//     goldmark's defaults through NewParser (markdown/containerdepth.go),
//     extension.Strikethrough and extension.TaskList (render_config.go), and
//     gnoweb's own in markdown/: ext_emphasis.go, ext_footnote.go,
//     ext_buttons.go, ext_icons.go, ext_math.go and ext_mentions.go. Their
//     trigger bytes are ` ! [ ] < * _ ~ \ $ @ and the space.
//   - goldmark offers a byte to the inline parsers only when it is unescaped
//     punctuation, a space or the first byte of a run (parseBlock in
//     parser/parser.go), so an escaped punctuation byte starts nothing.
//   - The math parser opens on $, $$, \\( or \\[ (ext_math.go). A $ is never
//     bare. Each backslash goldmark offers it is one escapeText wrote,
//     followed by the character it escapes. An opener would need that
//     character to be a backslash with a bare ( or [ after it, and
//     escapeText never writes a bare ( or [.
//   - Bare URLs and www. names stay text: gnoweb does not load goldmark's
//     linkify extension (NewDefaultGoldmarkOptions in render_config.go,
//     NewHTMLRenderer in render.go).
//   - The & # ; of &#103; are bare, but no inline parser triggers on them.
//
// It does not judge meaning: look-alike characters and misleading text pass
// through as text. Bidi controls never reach it, because Sign refuses them.
func escapeText(s string) string {
	var b strings.Builder
	wordStart := true
	for i := 0; i < len(s); i++ {
		c := s[i]
		if isASCIIPunct(c) {
			b.WriteByte('\\')
			b.WriteByte(c)
			wordStart = false
			continue
		}
		if c == 'g' && wordStart && i+1 < len(s) && s[i+1] == '1' {
			b.WriteString("&#103;")
			wordStart = false
			continue
		}
		b.WriteByte(c)
		wordStart = c == ' '
	}
	return b.String()
}

// isASCIIPunct reports whether c is in CommonMark's ASCII punctuation set:
// ! through /, : through @, [ through `, and { through ~. Every byte of a
// multi-byte UTF-8 rune is 0x80 or above, so none of them match.
func isASCIIPunct(c byte) bool {
	return (c >= '!' && c <= '/') || (c >= ':' && c <= '@') || (c >= '[' && c <= '`') || (c >= '{' && c <= '~')
}
