package wiki

import (
	"net/url"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Wiki links: [[slug]] or [[slug|label]] in a page body links to another
// page. [[Some Title]] is turned into the slug some-title. Links inside code
// are left alone. Each page records its outgoing links, and backlinks holds
// the reverse index so a page can list who links to it.

// maxLinksPerPage caps the links indexed per page, which bounds what an
// edit pays to update the backlink index.
const maxLinksPerPage = 100

// backlinks keys are "target/source"; '/' never appears in a slug, so all
// sources of one target are a contiguous range.
var backlinks = avl.NewTree()

// toSlug turns link text into a slug: lowercase, spaces and underscores
// become dashes. Returns "" if the result is not a valid slug.
func toSlug(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	var sb strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == ' ' || c == '_' {
			c = '-'
		}
		if c == '-' && (sb.Len() == 0 || strings.HasSuffix(sb.String(), "-")) {
			continue
		}
		sb.WriteByte(c)
	}
	out := strings.TrimRight(sb.String(), "-")
	if !IsValidSlug(out) {
		return ""
	}
	return out
}

// replaceWikiLinks rewrites every [[...]] in one line, outside inline code
// spans, with repl(slug, label). Links whose target is not a valid slug are
// left as they are.
func replaceWikiLinks(l string, repl func(slug, label string) string) string {
	if !strings.Contains(l, "[[") {
		return l
	}
	var sb strings.Builder
	i := 0
	for i < len(l) {
		if l[i] == '`' {
			n := 0
			for i+n < len(l) && l[i+n] == '`' {
				n++
			}
			run := l[i : i+n]
			end := strings.Index(l[i+n:], run)
			if end < 0 {
				sb.WriteString(run)
				i += n
				continue
			}
			sb.WriteString(l[i : i+n+end+n])
			i += n + end + n
			continue
		}
		if strings.HasPrefix(l[i:], "[[") {
			end := strings.Index(l[i+2:], "]]")
			if end >= 0 {
				inner := l[i+2 : i+2+end]
				target, label, hasLabel := strings.Cut(inner, "|")
				if !hasLabel {
					label = target
				}
				if slug := toSlug(target); slug != "" && !strings.Contains(inner, "[") {
					sb.WriteString(repl(slug, strings.TrimSpace(label)))
					i += 2 + end + 2
					continue
				}
			}
		}
		sb.WriteByte(l[i])
		i++
	}
	return sb.String()
}

// mapOutsideCode applies fn to every line that is not inside a fenced code
// block. Every line, inside code or not, also goes through guardFormStart:
// this fence tracking is only an approximation of goldmark's, so it must
// never be what keeps a form from rendering.
func mapOutsideCode(body string, fn func(string) string) string {
	lines := strings.Split(body, "\n")
	var fence string
	for i, l := range lines {
		t := strings.TrimLeft(l, " \t")
		if fence != "" {
			if closesFence(t, fence) {
				fence = ""
			}
			lines[i] = guardFormStart(l)
			continue
		}
		if f := opensFence(t); f != "" {
			fence = f
			continue
		}
		lines[i] = guardFormStart(fn(l))
	}
	return strings.Join(lines, "\n")
}

// wikiLinks returns the distinct pages body links to, in order of first
// appearance, without self, capped at maxLinksPerPage.
//
// Every edit pays for this, and each byte a string function scans costs gas,
// so it jumps between occurrences of "[[" and fence markers instead of
// walking every line.
func wikiLinks(self, body string) []string {
	pos := strings.Index(body, "[[")
	if pos < 0 {
		return nil
	}
	fences := fencedRanges(body)
	var out []string
	seen := map[string]bool{}
	for pos >= 0 && len(out) < maxLinksPerPage {
		start, end := lineAt(body, pos)
		if !inRanges(fences, start) {
			replaceWikiLinks(body[start:end], func(slug, _ string) string {
				if slug != self && !seen[slug] && len(out) < maxLinksPerPage {
					seen[slug] = true
					out = append(out, slug)
				}
				return ""
			})
		}
		next := strings.Index(body[end:], "[[")
		if next < 0 {
			break
		}
		pos = end + next
	}
	return out
}

// lineAt returns the bounds of the line holding byte i.
func lineAt(s string, i int) (start, end int) {
	start = strings.LastIndexByte(s[:i], '\n') + 1
	end = strings.IndexByte(s[i:], '\n')
	if end < 0 {
		return start, len(s)
	}
	return start, i + end
}

// fencedRanges returns the byte ranges [start, end) of fenced code blocks,
// fence lines included. Only lines holding a fence marker are inspected.
func fencedRanges(body string) [][2]int {
	// Start offsets of lines that may open or close a fence, in order.
	var cands []int
	for _, marker := range []string{"```", "~~~"} {
		from := 0
		for {
			i := strings.Index(body[from:], marker)
			if i < 0 {
				break
			}
			start, end := lineAt(body, from+i)
			cands = append(cands, start)
			from = end
		}
	}
	sortInts(cands)

	var out [][2]int
	fence, open := "", 0
	last := -1
	for _, start := range cands {
		if start == last {
			continue // a line holding both markers
		}
		last = start
		_, end := lineAt(body, start)
		t := strings.TrimLeft(body[start:end], " \t")
		if fence == "" {
			if f := opensFence(t); f != "" {
				fence, open = f, start
			}
		} else if closesFence(t, fence) {
			out = append(out, [2]int{open, end})
			fence = ""
		}
	}
	if fence != "" {
		out = append(out, [2]int{open, len(body)})
	}
	return out
}

func inRanges(rs [][2]int, i int) bool {
	for _, r := range rs {
		if i >= r[0] && i < r[1] {
			return true
		}
	}
	return false
}

// sortInts is an insertion sort: fence lines are few.
func sortInts(a []int) {
	for i := 1; i < len(a); i++ {
		for j := i; j > 0 && a[j] < a[j-1]; j-- {
			a[j], a[j-1] = a[j-1], a[j]
		}
	}
}

// linkify renders [[links]] as Markdown links. Links to missing pages point
// at the new-page form.
func linkify(l string) string {
	return replaceWikiLinks(l, func(slug, label string) string {
		if label == "" {
			label = slug
		}
		label = escapeInline(label)
		if Exists(slug) {
			return "[" + label + "](" + pageURL(slug) + ")"
		}
		return "[" + label + " ✚](" + base + ":_new?slug=" + url.QueryEscape(slug) + " \"Not written yet: click to create it\")"
	})
}

// renderBody prepares a stored body for display: form tags are neutralized
// and wiki links are resolved, both outside code.
func renderBody(body string) string {
	return mapOutsideCode(body, func(l string) string {
		return linkify(neutralizeLine(l))
	})
}

// updateLinks replaces the outgoing links of page p and keeps the backlink
// index in step.
func updateLinks(p *PageData, body string) {
	next := wikiLinks(p.Slug, body)
	keep := map[string]bool{}
	for _, s := range next {
		keep[s] = true
	}
	had := map[string]bool{}
	for _, s := range p.Out {
		had[s] = true
		if !keep[s] {
			backlinks.Remove(s + "/" + p.Slug)
		}
	}
	// Only new links touch the index: a Set rewrites tree nodes even when
	// the key is already there.
	for _, s := range next {
		if !had[s] {
			backlinks.Set(s+"/"+p.Slug, true)
		}
	}
	p.Out = next
}

// Backlinks returns the slugs of the pages that link to slug, sorted, at
// most max of them (0 means no cap).
func Backlinks(slug string, max int) []string {
	var out []string
	// '0' is the byte right after '/', so this range is exactly "slug/...".
	backlinks.Iterate(slug+"/", slug+"0", func(k string, _ any) bool {
		out = append(out, k[len(slug)+1:])
		return max > 0 && len(out) >= max
	})
	return out
}

// Links returns the pages slug links to.
func Links(slug string) []string {
	p := getPage(slug)
	if p == nil {
		return nil
	}
	return append([]string(nil), p.Out...)
}
