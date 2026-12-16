package lorekeeper

import (
	"net/url"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// Wiki links: [[slug]] or [[slug|label]] in a page body links to another
// page. [[Some Title]] is turned into the slug some-title. Links inside code
// are left alone. inbound holds the reverse index, so a page can list who
// links to it.

// maxLinksPerPage caps the links indexed per page, which bounds what an
// edit pays to update the backlink index.
const maxLinksPerPage = 100

// inbound maps a page name to the pages that link to it, as one string with
// a line per source: "+source\n" while it links there, "-source\n" once it
// no longer does.
//
// One string per target is what keeps a link cheap. A tree node per link
// took about 2 KB of storage on chain, 0.2 GNOT of deposit for every
// [[link]] at 100ugnot a byte; here a link adds the source's name and two
// bytes to a value that is already stored.
//
// A link that goes away keeps its line, with the mark turned, so the same
// bytes stay stored. The chain refunds the storage deposit of whatever a
// transaction frees to that transaction's caller: if blanking a page freed
// what its author paid for, the vandal would be paid for the vandalism, and
// the author would pay again to revert it.
var inbound = avl.NewTree() // target slug -> string

// setInbound records whether source links to target.
func setInbound(target, source string, live bool) {
	list, _ := inbound.Get(target).(string)
	want, other := "+"+source+"\n", "-"+source+"\n"
	if !live {
		want, other = other, want
	}
	if lineIndex(list, want) >= 0 {
		return
	}
	if i := lineIndex(list, other); i >= 0 {
		list = list[:i] + want + list[i+len(other):]
	} else if live {
		list += want
	} else {
		return // it never linked there
	}
	inbound.Set(target, list)
}

// lineIndex returns where line, which ends in "\n", starts in list as a
// whole line, or -1.
func lineIndex(list, line string) int {
	if strings.HasPrefix(list, line) {
		return 0
	}
	if i := strings.Index(list, "\n"+line); i >= 0 {
		return i + 1
	}
	return -1
}

// toSlug turns link text into a slug: lowercase, spaces and underscores
// become dashes. A package path such as gno.land/r/alice/app links to that
// package's docs page. Returns "" if the result is not a valid slug.
func toSlug(s string) string {
	// Most links name the page as it is: [[page-name]].
	if n := len(s); n > 0 && s[n-1] != '-' && isPlainSlug(s) {
		return s
	}
	s = strings.ToLower(strings.TrimSpace(s))
	if strings.Contains(s, "/") {
		return PkgSlug(s)
	}
	var sb strings.Builder
	dash := true // no dash at the start, and none after another
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == ' ' || c == '_' {
			c = '-'
		}
		if c == '-' {
			if dash {
				continue
			}
			dash = true
		} else {
			dash = false
		}
		sb.WriteByte(c)
	}
	out := strings.TrimRight(sb.String(), "-")
	if !IsValidSlug(out) {
		return ""
	}
	return out
}

// codeSpans returns the byte ranges of the inline code spans of line l: a
// run of n backticks opens a span that the next run of exactly n closes. It
// reads the line once. The runs are linked by length first, so an opener
// finds its closer without scanning the text again: a line made of many
// unmatched runs costs no more than any other line of its size.
func codeSpans(l string) [][2]int {
	var pos, size []int
	run := -1 // where the run of backticks being read started
	for i, c := range l {
		if c == '`' {
			if run < 0 {
				run = i
			}
		} else if run >= 0 {
			pos, size = append(pos, run), append(size, i-run)
			run = -1
		}
	}
	if run >= 0 {
		pos, size = append(pos, run), append(size, len(l)-run)
	}
	if len(pos) < 2 {
		return nil
	}
	// next[k] is the next run as long as run k, or -1.
	next := make([]int, len(pos))
	last := map[int]int{}
	for k := len(pos) - 1; k >= 0; k-- {
		next[k] = -1
		if v, ok := last[size[k]]; ok {
			next[k] = v
		}
		last[size[k]] = k
	}
	var out [][2]int
	for k := 0; k < len(pos); {
		c := next[k]
		if c < 0 {
			k++
			continue
		}
		out = append(out, [2]int{pos[k], pos[c] + size[c]})
		k = c + 1
	}
	return out
}

// replaceWikiLinks rewrites every [[...]] in one line, outside inline code
// spans, with repl(slug, label). Links whose target is not a valid slug are
// left as they are. Each "[[" and "]]" is looked at a bounded number of
// times, whatever the line holds.
func replaceWikiLinks(l string, repl func(slug, label string) string) string {
	return rewriteLinks(l, true, repl)
}

// rewriteLinks is replaceWikiLinks for a line already known to hold "[[";
// ticks says whether it may hold inline code.
func rewriteLinks(l string, ticks bool, repl func(slug, label string) string) string {
	var spans [][2]int
	if ticks {
		spans = codeSpans(l)
	}
	var sb strings.Builder
	i, si := 0, 0
	for i < len(l) {
		j := strings.Index(l[i:], "[[")
		if j < 0 {
			break
		}
		j += i
		for si < len(spans) && spans[si][1] <= j {
			si++
		}
		if si < len(spans) && spans[si][0] <= j {
			// Inside code: copy through the end of the span.
			sb.WriteString(l[i:spans[si][1]])
			i = spans[si][1]
			continue
		}
		end := strings.Index(l[j+2:], "]]")
		if end < 0 {
			break
		}
		inner := l[j+2 : j+2+end]
		if k := strings.LastIndex(inner, "[["); k >= 0 {
			// The innermost "[[" is the one this "]]" closes.
			sb.WriteString(l[i : j+2+k])
			i = j + 2 + k
			continue
		}
		target, label, hasLabel := strings.Cut(inner, "|")
		if !hasLabel {
			label = target
		}
		if slug := toSlug(target); slug != "" && !strings.Contains(inner, "[") && !strings.Contains(inner, "`") {
			sb.WriteString(l[i:j])
			sb.WriteString(repl(slug, strings.TrimSpace(label)))
			i = j + 2 + end + 2
			continue
		}
		sb.WriteString(l[i : j+2])
		i = j + 2
	}
	sb.WriteString(l[i:])
	return sb.String()
}

// wikiLinks returns the distinct pages body links to, in order of first
// appearance, without self, capped at maxLinksPerPage. Every edit pays for
// this: see scanLines.
func wikiLinks(self, body string) []string {
	var out []string
	seen := map[string]bool{}
	scanLines(body, markLink, func(start, end, marks int) bool {
		rewriteLinks(body[start:end], marks&markTick != 0, func(slug, _ string) string {
			if slug != self && !seen[slug] && len(out) < maxLinksPerPage {
				seen[slug] = true
				out = append(out, slug)
			}
			return ""
		})
		return len(out) < maxLinksPerPage
	})
	return out
}

// maxRenderedLinks caps the [[links]] resolved in one render. Each one costs a
// lookup; past the cap, links are shown as plain text, so a page full of links
// cannot push its render past the query gas limit. Edit indexes at most
// maxLinksPerPage distinct links, so a real page never reaches this cap.
const maxRenderedLinks = 2 * maxLinksPerPage

// linker renders [[links]] as Markdown links for one render. Links to missing
// pages point at the new-page form. Lookups are cached per slug.
type linker struct {
	n      int
	exists map[string]bool
}

func newLinker() *linker { return &linker{exists: map[string]bool{}} }

func (lk *linker) linkify(l string, ticks bool) string {
	return rewriteLinks(l, ticks, func(slug, label string) string {
		if label == "" {
			label = slug
		}
		label = escapeInline(label)
		lk.n++
		if lk.n > maxRenderedLinks {
			return label
		}
		ok, seen := lk.exists[slug]
		if !seen {
			ok = Exists(slug)
			lk.exists[slug] = ok
		}
		if ok {
			return "[" + label + "](" + pageURL(slug) + ")"
		}
		return "[" + label + " ✚](" + base + ":_new?slug=" + url.QueryEscape(slug) + " \"Not written yet: click to create it\")"
	})
}

// renderBody prepares a stored body for display. [[links]] are resolved
// outside code, then the text goes through the chain's sanitizer for user
// Markdown with full block structure (sanitize.BlockRich), and through
// finishBody. Headings, lists, tables, images and code survive. Forms,
// buttons, gno-* containers, alerts, HTML blocks, footnotes and link
// reference definitions do not, and an open code fence is closed: whatever
// follows the body on the page is out of its reach, and a page cannot draw
// the boxes the wiki uses for its own warnings.
func renderBody(body string) string {
	if body == "" {
		return ""
	}
	lk := newLinker()
	typed := map[string]bool{}
	var sb strings.Builder
	at := 0
	scanLines(body, markLink|markTick, func(start, end, marks int) bool {
		l := body[start:end]
		if marks&markTick != 0 && marks&(markOpen|markClose) != 0 {
			noteCodeBrackets(l, typed)
		}
		if marks&markLink != 0 {
			sb.WriteString(body[at:start])
			sb.WriteString(lk.linkify(l, marks&markTick != 0))
			at = end
		}
		return true
	})
	if at > 0 {
		sb.WriteString(body[at:])
		body = sb.String()
	}
	return finishBody(sanitize.BlockRich(body), typed)
}

// updateLinks moves the backlink index from the links of prev, the body
// being replaced, to those of body. Only links that changed touch storage.
func updateLinks(slug, prev, body string) {
	next := wikiLinks(slug, body)
	var old []string
	if prev != "" {
		old = wikiLinks(slug, prev)
	}
	keep := map[string]bool{}
	for _, s := range next {
		keep[s] = true
	}
	had := map[string]bool{}
	for _, s := range old {
		had[s] = true
		if !keep[s] {
			setInbound(s, slug, false)
		}
	}
	for _, s := range next {
		if !had[s] {
			setInbound(s, slug, true)
		}
	}
}

// Backlinks returns the slugs of the pages that link to slug, in the order
// they first linked to it, at most max of them (0 means no cap).
func Backlinks(slug string, max int) []string {
	list, _ := inbound.Get(slug).(string)
	var out []string
	start := 0
	for i, c := range list {
		if c != '\n' {
			continue
		}
		if list[start] == '+' {
			out = append(out, list[start+1:i])
			if max > 0 && len(out) >= max {
				break
			}
		}
		start = i + 1
	}
	return out
}

// Links returns the pages the current revision of slug links to.
func Links(slug string) []string {
	p := getPage(slug)
	if p == nil {
		return nil
	}
	return wikiLinks(slug, p.Current().Body)
}
