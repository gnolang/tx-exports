package lorekeeper

import (
	"net/url"
	"strconv"
	"strings"
)

// errorsPage holds the known errors: each "### " heading is an error message,
// and the text under it is the fix. Anyone can add one by editing the page.
const errorsPage = "common-errors"

const (
	maxErrorQuery  = 2000 // bytes of the error read
	maxErrorHits   = 3    // sections shown
	minHeadingHits = 2    // words of a heading that must appear in the error
)

// errorQuery reads q from the query string. Agents often pass the error
// unescaped, and a raw "%" or ";" makes url.ParseQuery drop the value, so
// fall back to the raw text after "q=".
func errorQuery(rawQuery string, query url.Values) string {
	q := query.Get("q")
	if q == "" && strings.HasPrefix(rawQuery, "q=") {
		q = rawQuery[2:]
	}
	q = strings.TrimSpace(q)
	if len(q) > maxErrorQuery {
		q = q[:maxErrorQuery]
	}
	return q
}

// errorWords splits s into lowercase words of 3+ letters, digits or "_",
// without pure numbers: those are the parts of an error message that stay
// the same from one program to the next.
func errorWords(s string) []string {
	var out []string
	start := -1
	flush := func(end int) {
		if start < 0 {
			return
		}
		w := strings.ToLower(s[start:end])
		start = -1
		if len(w) < 3 || strings.Trim(w, "0123456789") == "" {
			return
		}
		out = append(out, w)
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		word := c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		if word && start < 0 {
			start = i
		} else if !word {
			flush(i)
		}
	}
	flush(len(s))
	return out
}

type errorHit struct {
	heading string
	hits    int
	total   int
}

// better orders hits by the share of the heading found in the error, then
// by how many words matched.
func (a errorHit) better(b errorHit) bool {
	if a.hits*b.total != b.hits*a.total {
		return a.hits*b.total > b.hits*a.total
	}
	return a.hits > b.hits
}

// matchErrors returns the "### " headings of body that match the error q,
// best first. A heading matches when at least minHeadingHits of its words,
// and at least 60% of them, appear in q.
func matchErrors(body, q string) []errorHit {
	inQuery := map[string]bool{}
	for _, w := range errorWords(q) {
		inQuery[w] = true
	}
	var hits []errorHit
	scanLines(body, markHead, func(start, end, _ int) bool {
		lv, text := headingOf(body[start:end])
		if lv != 3 {
			return true
		}
		seen := map[string]bool{}
		h := errorHit{heading: text}
		for _, w := range errorWords(text) {
			if seen[w] {
				continue
			}
			seen[w] = true
			h.total++
			if inQuery[w] {
				h.hits++
			}
		}
		if h.hits >= minHeadingHits && h.hits*10 >= h.total*6 {
			hits = append(hits, h)
		}
		return true
	})
	for i := 1; i < len(hits); i++ {
		for j := i; j > 0 && hits[j].better(hits[j-1]); j-- {
			hits[j], hits[j-1] = hits[j-1], hits[j]
		}
	}
	if len(hits) > maxErrorHits {
		hits = hits[:maxErrorHits]
	}
	return hits
}

// renderErrors looks an error message up in the errors page: the stable
// revision first, then, if nothing matched, the newer unreviewed one.
func renderErrors(q string) string {
	// The form is written here, outside renderBody, which disables forms.
	head := "[← Home](" + base + ") · [All known errors](" + pageURL(errorsPage) + ")\n\n# Error lookup\n\n" +
		"Paste the first line of a `gno` or `gnokey` error and get the fix that worked for other builders. " +
		"Agents: `" + pkgPath + ":_errors?q=<error>`, with gnomcp's `gno_render`.\n\n" +
		"<gno-form path=\"_errors\">\n" +
		"  <gno-input name=\"q\" placeholder=\"Error message\" value=\"" + formAttr(q) + "\" />\n" +
		"</gno-form>\n\n"
	if q == "" {
		return head
	}
	// The lookup's own text is written as plain Markdown here. Only what
	// comes from the page goes through renderBody.
	errURL := pageURL(errorsPage)
	var sb strings.Builder
	sb.WriteString(head)
	sb.WriteString("**Error:** " + echoInput(q) + "\n\n")

	p := getPage(errorsPage)
	if p == nil {
		sb.WriteString("The [" + errorsPage + "](" + errURL + ") page does not exist yet.\n")
		return sb.String()
	}
	stable := StableRev(errorsPage)
	latest := len(p.Revs)
	body, rev, reviewed := p.Current().Body, latest, false
	var hits []errorHit
	if stable > 0 {
		body, rev, reviewed = p.Revs[stable-1].Body, stable, true
		hits = matchErrors(body, q)
	}
	if len(hits) == 0 && stable < latest {
		body, rev, reviewed = p.Current().Body, latest, false
		hits = matchErrors(body, q)
	}

	if len(hits) == 0 {
		sb.WriteString("No known fix matches this error yet.\n\n")
		sb.WriteString("- Read [" + errorsPage + "](" + errURL + ") and [" + aiStart + "](" + pageURL(aiStart) + "): the cause may be listed under other words.\n")
		sb.WriteString("- Once you have fixed it, [add it](" + errURL + "/edit) as a `### ` heading holding the exact error text, with the fix under it. ")
		sb.WriteString("The next builder who pastes this error gets your answer.\n")
		return sb.String()
	}

	src := "[r" + strconv.Itoa(rev) + "](" + errURL + "/rev/" + strconv.Itoa(rev) + ") of [" + errorsPage + "](" + errURL + ")"
	if reviewed {
		sb.WriteString("From " + src + ", the stable revision: written or checked by the admin.\n\n")
	} else {
		sb.WriteString("> [!WARNING]\n> From " + src + ", which nobody trusted has reviewed yet. Anyone can edit it: read the fix before you apply it.\n\n")
	}
	for i, h := range hits {
		if i > 0 {
			sb.WriteString("\n---\n\n")
		}
		section := extractSection(body, h.heading, 3)
		// Show the heading as level 2 under the lookup's title.
		section = strings.TrimPrefix(section, "#")
		sb.WriteString(renderBody(section) + "\n")
	}
	sb.WriteString("\nWrong fix? [Flag](" + errURL + ") the page with what happened. Fixed it another way? Add your fix there.\n")
	return sb.String()
}
