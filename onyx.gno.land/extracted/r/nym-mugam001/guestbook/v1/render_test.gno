// Does not cover how a browser draws the markdown; it checks the text Render returns (the z0 filetest pins a whole page).

package guestbook

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

const emptyPage = `# Guestbook

Anyone can sign with a message of up to 280 characters. Send GNOT with your Sign call to tip the owner; tips wait here until the owner withdraws them.

**0 entries** and **0 GNOT** in tips waiting for the owner.

## Sign

<gno-form exec="Sign">
<gno-input name="message" placeholder="Your message" description="1 to 280 characters, on one line. This form signs without a tip." required="true" />
</gno-form>

## Entries

No entries yet. Be the first to sign.
`

const notFoundPage = "# Not found\n\nThis guestbook has no page at that address. [Go to the guestbook](/r/nym-mugam001/guestbook/v1)\n"

// commonMarkPunct is the ASCII punctuation list from the CommonMark spec,
// written out by hand so the tests do not trust isASCIIPunct's ranges.
const commonMarkPunct = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

func signMany(cur realm, n int) {
	for i := 1; i <= n; i++ {
		signAs(cur, alice, "entry "+strconv.Itoa(i), 0)
	}
}

// entryLines returns the list items of a rendered page, in order.
func entryLines(page string) []string {
	var lines []string
	for _, line := range strings.Split(page, "\n") {
		if strings.HasPrefix(line, "- **") {
			lines = append(lines, line)
		}
	}
	return lines
}

// entryIDs returns the id at the start of each list item.
func entryIDs(page string) []int {
	var ids []int
	for _, line := range entryLines(page) {
		rest := strings.TrimPrefix(line, "- **")
		n, err := strconv.Atoi(rest[:strings.Index(rest, ".")])
		if err != nil {
			panic(err)
		}
		ids = append(ids, n)
	}
	return ids
}

// messagePart returns the escaped message at the end of a list item: the
// realm's own text holds no ": ", so the first one starts the message.
func messagePart(line string) string {
	return line[strings.Index(line, ": ")+2:]
}

// unescape reverses escapeText and reports any byte escapeText never leaves
// bare: ASCII punctuation without its backslash, or a "g1" at a word start.
// It also reports an &#103; anywhere else, since escapeText writes none there.
func unescape(t *testing.T, s string) string {
	var b strings.Builder
	wordStart := true
	for i := 0; i < len(s); i++ {
		c := s[i]
		if strings.HasPrefix(s[i:], "&#103;") {
			if !wordStart || !strings.HasPrefix(s[i+len("&#103;"):], "1") {
				t.Errorf("&#103; that does not start a g1 at a word start, at byte %d of %q", i, s)
			}
			b.WriteByte('g')
			i += len("&#103;") - 1
			wordStart = false
			continue
		}
		if c == '\\' {
			if i+1 >= len(s) || strings.IndexByte(commonMarkPunct, s[i+1]) < 0 {
				t.Errorf("backslash without punctuation at byte %d of %q", i, s)
				return ""
			}
			b.WriteByte(s[i+1])
			i++
			wordStart = false
			continue
		}
		if strings.IndexByte(commonMarkPunct, c) >= 0 {
			t.Errorf("bare %q at byte %d of %q", string(c), i, s)
		}
		if c == 'g' && wordStart && strings.HasPrefix(s[i+1:], "1") {
			t.Errorf("bare g1 at a word start at byte %d of %q", i, s)
		}
		b.WriteByte(c)
		wordStart = c == ' '
	}
	return b.String()
}

func TestRenderNoEntries(cur realm, t *testing.T) {
	reset(cur)
	uassert.Equal(t, emptyPage, Render(""))
	uassert.Equal(t, emptyPage, Render("page/1"))
	uassert.Equal(t, notFoundPage, Render("page/2"))
}

func TestRenderCountTipsAndEntry(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "gm", 0)
	signAs(cur, bob, "tipped", 1500000)
	page := Render("")
	uassert.True(t, strings.Contains(page, "**2 entries** and **1.5 GNOT** in tips waiting for the owner."), page)
	uassert.True(t, strings.Contains(page, "\n- **2.** ["+bob.String()+"](/u/"+bob.String()+") at block 123, tip 1.5 GNOT: tipped\n"), page)
	uassert.True(t, strings.Contains(page, "\n- **1.** ["+alice.String()+"](/u/"+alice.String()+") at block 123: gm\n"), page)

	reset(cur)
	signAs(cur, alice, "one", 0)
	uassert.True(t, strings.Contains(Render(""), "**1 entry** and **0 GNOT**"))
}

func TestRenderNewestFirst(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 3)
	uassert.Equal(t, "3 2 1", joinInts(entryIDs(Render(""))))
	uassert.True(t, strings.Contains(Render(""), ": entry 3\n"))
}

func TestRenderTwentyEntriesIsOnePage(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 20)
	page := Render("")
	uassert.Equal(t, 20, len(entryLines(page)))
	uassert.Equal(t, 20, entryIDs(page)[0])
	uassert.Equal(t, 1, entryIDs(page)[19])
	uassert.False(t, strings.Contains(page, "Page "), "one page needs no page links")
	uassert.Equal(t, page, Render("page/1"))
	uassert.Equal(t, notFoundPage, Render("page/2"))
}

func TestRenderTwentyOneEntriesIsTwoPages(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 21)
	first := Render("")
	uassert.Equal(t, 20, len(entryLines(first)))
	uassert.Equal(t, 21, entryIDs(first)[0])
	uassert.Equal(t, 2, entryIDs(first)[19])
	uassert.True(t, strings.HasSuffix(first, "\n\nPage 1 of 2. [Next page](/r/nym-mugam001/guestbook/v1:page/2)\n"), first)
	uassert.False(t, strings.Contains(first, "Previous page"))

	second := Render("page/2")
	uassert.Equal(t, "1", joinInts(entryIDs(second)))
	uassert.True(t, strings.HasSuffix(second, "\n\nPage 2 of 2. [Previous page](/r/nym-mugam001/guestbook/v1:page/1)\n"), second)
	uassert.False(t, strings.Contains(second, "Next page"))
	uassert.True(t, strings.Contains(second, "**21 entries**"))
}

func TestRenderMiddlePageLinksBothWays(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 41)
	middle := Render("page/2")
	uassert.Equal(t, 20, len(entryLines(middle)))
	uassert.Equal(t, 21, entryIDs(middle)[0])
	uassert.True(t, strings.HasSuffix(middle, "\n\nPage 2 of 3. [Previous page](/r/nym-mugam001/guestbook/v1:page/1) [Next page](/r/nym-mugam001/guestbook/v1:page/3)\n"), middle)
	uassert.Equal(t, "1", joinInts(entryIDs(Render("page/3"))))
}

func TestRenderPageBeyondEndIsNotFound(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 21)
	for _, path := range []string{"page/3", "page/4", "page/999999999"} {
		uassert.Equal(t, notFoundPage, Render(path), path)
	}
}

func TestRenderUnknownPathIsNotFound(cur realm, t *testing.T) {
	reset(cur)
	signMany(cur, 1)
	for _, path := range []string{
		"x", "page", "page/", "page/0", "page/01", "page/-1", "page/+1", "page/1/",
		"page/1x", "page/ 1", "Page/1", "/page/1", "page/1?x=1", "?x=1",
		"page/1234567890", "page/99999999999999999999",
	} {
		uassert.Equal(t, notFoundPage, Render(path), path)
	}
}

// C26: each attack is kept as the text the user typed, and none of it can
// open a link, image, heading, HTML tag, gno-form, code span, table, mention
// or math.
func TestRenderEscapesUserText(cur realm, t *testing.T) {
	reset(cur)
	attacks := []struct{ message, escaped string }{
		{"[x](javascript:alert(1))", `\[x\]\(javascript\:alert\(1\)\)`},
		{"![i](https://e.x/a.png)", `\!\[i\]\(https\:\/\/e\.x\/a\.png\)`},
		{"# h", `\# h`},
		{"<b>x</b>", `\<b\>x\<\/b\>`},
		{`<gno-form exec="Withdraw">`, `\<gno\-form exec\=\"Withdraw\"\>`},
		{"</gno-form>", `\<\/gno\-form\>`},
		{"`code`", "\\`code\\`"},
		{"| a | b |", `\| a \| b \|`},
		{"|---|---|", `\|\-\-\-\|\-\-\-\|`},
		{"@user", `\@user`},
		{"$$x$$", `\$\$x\$\$`},
		{`\\(x\\)`, `\\\\\(x\\\\\)`},
		{"see " + bob.String(), "see &#103;" + bob.String()[1:]},
		{"&#106;avascript", `\&\#106\;avascript`},
		{"<https://e.x>", `\<https\:\/\/e\.x\>`},
		{"**bold** _it_ ~~s~~ [^1]", `\*\*bold\*\* \_it\_ \~\~s\~\~ \[\^1\]`},
		{"    four spaces", "    four spaces"},
	}
	for _, a := range attacks {
		signAs(cur, alice, a.message, 0)
	}
	page := Render("")
	lines := entryLines(page)
	uassert.Equal(t, len(attacks), len(lines))
	for i, a := range attacks {
		line := lines[len(lines)-1-i]
		uassert.Equal(t, a.escaped, messagePart(line), a.message)
		uassert.Equal(t, a.message, unescape(t, messagePart(line)), a.message)
	}

	// The realm's own structure is all that is left: one form, three
	// headings, and one link per entry (the author).
	var forms, closes, gnoTags, headings int
	for _, line := range strings.Split(page, "\n") {
		if line == `<gno-form exec="Sign">` {
			forms++
		}
		if line == "</gno-form>" {
			closes++
		}
		if strings.HasPrefix(line, "<gno-") {
			gnoTags++
		}
		if strings.HasPrefix(line, "#") {
			headings++
		}
	}
	uassert.Equal(t, 1, forms)
	uassert.Equal(t, 1, closes)
	uassert.Equal(t, 2, gnoTags)
	uassert.Equal(t, 3, headings)
	uassert.Equal(t, len(attacks), strings.Count(page, "]("))
	uassert.Equal(t, 2, strings.Count(page, "<gno-"))
}

// The whole page, written by hand: ordinary words keep every "g", and only a
// "g1" at a word start, where gnoweb would link an address, is escaped. After
// an escaped bracket the address stays as typed, because gnoweb's mention
// parser only looks for one at a space or where a run of text starts.
func TestRenderGoldenPlainWordsEscapedAddress(cur realm, t *testing.T) {
	reset(cur)
	signAs(cur, alice, "good game, gg", 0)
	signAs(cur, bob, "my address is "+bob.String(), 0)
	signAs(cur, alice, bob.String(), 0)
	signAs(cur, alice, "("+bob.String()+")", 0)
	const want = `# Guestbook

Anyone can sign with a message of up to 280 characters. Send GNOT with your Sign call to tip the owner; tips wait here until the owner withdraws them.

**4 entries** and **0 GNOT** in tips waiting for the owner.

## Sign

<gno-form exec="Sign">
<gno-input name="message" placeholder="Your message" description="1 to 280 characters, on one line. This form signs without a tip." required="true" />
</gno-form>

## Entries

- **4.** [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/u/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh) at block 123: \(g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu\)
- **3.** [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/u/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh) at block 123: &#103;1vfhkyh6lta047h6lta047h6lta047h6l03vdhu
- **2.** [g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu](/u/g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu) at block 123: my address is &#103;1vfhkyh6lta047h6lta047h6lta047h6l03vdhu
- **1.** [g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh](/u/g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh) at block 123: good game\, gg
`
	uassert.Equal(t, want, Render(""))
}

func TestEscapeText(t *testing.T) {
	cases := []struct{ in, want string }{
		{"", ""},
		{"plain words", "plain words"},
		{"g", "g"},
		{"gm good game gg", "gm good game gg"},
		{"g1", "&#103;1"},
		{"ag g1", "ag &#103;1"},
		{"  g1", "  &#103;1"},
		{"gg1 ag1 x1g1", "gg1 ag1 x1g1"},
		{"g 1 g-1", `g 1 g\-1`},
		{"(g1)", `\(g1\)`},
		{"G1 upper", "G1 upper"},
		{"日本語 и émoji 😀", "日本語 и émoji 😀"},
		{commonMarkPunct, `\!\"\#\$\%\&\'\(\)\*\+\,\-\.\/\:\;\<\=\>\?\@\[\\\]\^\_\` + "`" + `\{\|\}\~`},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, escapeText(c.in), c.in)
	}
}

func TestIsASCIIPunct(t *testing.T) {
	for c := 0; c < 256; c++ {
		want := strings.IndexByte(commonMarkPunct, byte(c)) >= 0
		uassert.Equal(t, want, isASCIIPunct(byte(c)), strconv.Itoa(c))
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		ugnot int64
		want  string
	}{
		{0, "0"},
		{1, "0.000001"},
		{10000, "0.01"},
		{999999, "0.999999"},
		{1000000, "1"},
		{1500000, "1.5"},
		{123456789, "123.456789"},
		{9223372036854775807, "9223372036854.775807"},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, formatGNOT(c.ugnot), strconv.FormatInt(c.ugnot, 10))
	}
}

func joinInts(ids []int) string {
	parts := make([]string, len(ids))
	for i, id := range ids {
		parts[i] = strconv.Itoa(id)
	}
	return strings.Join(parts, " ")
}
