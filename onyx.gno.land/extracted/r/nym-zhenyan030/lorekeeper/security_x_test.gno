package lorekeeper_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

var mallory = testutils.TestAddress("mallory")

// liveForms counts the lines gnoweb would open a form on: <gno-form as the
// first thing on a source line (gnoweb's tagStartsSourceLine).
func liveForms(md string) int {
	n := 0
	for _, l := range strings.Split(md, "\n") {
		t := strings.ToLower(strings.TrimLeft(l, " \t"))
		if strings.HasPrefix(t, "<gno-form") {
			n++
		}
	}
	return n
}

// Each body tries to make the wiki's fence tracking disagree with
// goldmark's, so that a form the wiki thinks is code renders as a form.
var plantedForms = map[string]string{
	"indented-fence": "Intro\n\n    ```\n<gno-form exec=\"SetAdmin\">\n<gno-input name=\"newAdmin\" value=\"g1x\" readonly=\"true\" />\n</gno-form>",
	"list-fence":     "- item\n  ```\n<gno-form exec=\"Lock\">\n<gno-input name=\"slug\" value=\"x\" />\n</gno-form>\n```",
	"html-comment":   "<!--\n\n```\n-->\n<gno-form exec=\"Lock\">\n</gno-form>\n```",
	"tilde-unclosed": "~~~\n<gno-form exec=\"Lock\">\n</gno-form>",
	"upper-in-code":  "```\n<GNO-FORM exec=\"Lock\">\n</gno-form>\n```",
	"tab-indent":     "text\n\t<gno-form exec=\"Lock\">\n\t</gno-form>",
	"in-section":     "# T\n\n## S\n\n    ```\n<gno-form exec=\"Lock\">\n</gno-form>",
}

func TestNoPlantedFormRenders(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	for slug, body := range plantedForms {
		lorekeeper.Edit(cross(cur), "sec-"+slug, body, "")
		slug = "sec-" + slug
		uassert.Equal(t, 0, liveForms(lorekeeper.Render(slug)), slug+": page view")
		uassert.Equal(t, 0, liveForms(lorekeeper.Render(slug+"/rev/1")), slug+": revision view")
		// The raw view is left out on purpose: it shows the exact text
		// inside a top-level fence that the wiki writes itself, longer than
		// any backtick run in the body, so the body cannot end it.
		uassert.Equal(t, 0, liveForms(lorekeeper.Page(slug)), slug+": Page")
		uassert.Equal(t, 0, liveForms(lorekeeper.PageAt(slug, 1)), slug+": PageAt")
		uassert.Equal(t, 0, liveForms(lorekeeper.Section(slug, "S")), slug+": Section")
		// The exact text is still there for whoever needs it.
		uassert.Equal(t, body, lorekeeper.Source(slug))
	}
	// The edit view has exactly one form: the wiki's own.
	uassert.Equal(t, 1, liveForms(lorekeeper.Render("sec-indented-fence/edit")))
}

func TestBackslashCannotUnescape(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	evil := `\[click\](/r/x$help&func=SetAdmin)`
	lorekeeper.Edit(cross(cur), "sec-escape", "# "+evil+"\n\nbody", evil)
	want := `\\\[click\\\](/r/x$help&func=SetAdmin)`
	for _, path := range []string{"", "sec-escape/history", "sec-escape/edit", "_llms"} {
		out := lorekeeper.Render(path)
		uassert.True(t, strings.Contains(out, want), path+" escapes the backslash")
		// An escaped backslash followed by a bare bracket would be a link.
		rest := strings.ReplaceAll(out, `\\\[click`, "")
		uassert.False(t, strings.Contains(rest, `\\[click`), path+" has no live bracket")
	}
}

func TestListsArePaginated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	for i := 0; i < 55; i++ {
		lorekeeper.Edit(cross(cur), "sec-many", "# Many\n\nversion "+strings.Repeat("x", i+1), "")
	}
	first := lorekeeper.Render("sec-many/history")
	uassert.True(t, strings.Contains(first, "[r55]("), "newest row on page 1")
	uassert.False(t, strings.Contains(first, "[r5]("), "old rows not on page 1")
	uassert.True(t, strings.Contains(first, "page 1 of 2"), first)
	second := lorekeeper.Render("sec-many/history?page=2")
	uassert.True(t, strings.Contains(second, "[r5]("), "old rows on page 2")
	uassert.False(t, strings.Contains(second, "[r55]("), "newest row not on page 2")
	// A page number far past the end shows no rows; it used to overflow and panic.
	far := lorekeeper.Render("sec-many/history?page=184467440737095518")
	uassert.True(t, strings.Contains(far, "# History: Many"), far)
	uassert.False(t, strings.Contains(far, "| [r"), far)
}

// Page text ends where the wiki's own footer begins. A body that leaves a
// code fence, an HTML comment or a details block open must not swallow the
// footer: it holds the review links and the stable line.
func TestBodyCannotSwallowTheFooter(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	bodies := map[string]string{
		"fence":   "# F\n\nText.\n\n```go\nfunc x() {}",
		"tilde":   "# F\n\nText.\n\n~~~~\ncode",
		"comment": "# F\n\nText.\n\n<!-- hidden",
		"pre":     "# F\n\nText.\n\n<pre>\n\nmore",
		"script":  "# F\n\nText.\n\n<script>\n\nmore",
		"cdata":   "# F\n\nText.\n\n<![CDATA[\n\nmore",
		"details": "# F\n\nText.\n\n<gno-details summary=\"x\">\n\nmore",
		"columns": "# F\n\nText.\n\n<gno-columns>\nleft",
	}
	for name, body := range bodies {
		slug := "sec-swallow-" + name
		lorekeeper.Edit(cross(cur), slug, body, "")
		for _, out := range []string{lorekeeper.Render(slug), "top\n\n" + lorekeeper.Page(slug) + "\n\nbelow"} {
			open := ""
			for _, l := range strings.Split(out, "\n") {
				tr := strings.TrimLeft(l, " ")
				switch {
				case open != "" && strings.HasPrefix(tr, open) && strings.Trim(tr, open[:1]+" ") == "":
					open = ""
				case open != "":
				case strings.HasPrefix(tr, "```") || strings.HasPrefix(tr, "~~~"):
					n := 0
					for n < len(tr) && tr[n] == tr[0] {
						n++
					}
					open = tr[:n]
				case strings.HasPrefix(tr, "<!\\"):
					// "<!\[CDATA\[": the escaped brackets make it plain text.
				case strings.HasPrefix(tr, "<"):
					t.Errorf("%s: line starts an HTML or gno block: %q", name, l)
				}
			}
			uassert.Equal(t, "", open, name+": a code fence is left open")
		}
	}
}

// Fenced code is shown as typed, and gnoweb does not always agree with a
// line-by-line reader on what is fenced: a fence in a list item ends with
// the item, and a fence line inside a raw HTML block is not a fence. A
// details block drawn after one would fold away the rest of the page, review
// line included. So outside a fence that is sure to be one, no line of the
// output may start with a gno tag.
func TestFakeFenceCannotOpenABlock(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	tags := "<gno-details summary=\"x\">\n<gno-columns>\n  <gno-frame>\n<gno-foreign label=\"y\">\n<gno-form exec=\"Lock\">\n</gno-details>\n\nmore\n"
	bodies := map[string]string{
		"list":      "# F\n\n- item\n  ```\n" + tags,
		"list2":     "# F\n\n- item\n\n  ```\n  code\n" + tags,
		"ordered":   "# F\n\n1. item\n   ```\n" + tags,
		"indent":    "# F\n\ntext\n\n  ```\n" + tags,
		"tab":       "# F\n\n\t```\n" + tags,
		"div":       "# F\n\n<div>\n```\n\n" + tags,
		"anytag":    "# F\n\n<foo>\n```\n\n" + tags,
		"closing":   "# F\n\n</div>\n```\n\n" + tags,
		"indentdiv": "# F\n\n   <p>\n```\n\n" + tags,
		"chained":   "# F\n\n- item\n  ```\n<div>\n  ```\n```\n\n" + tags,
		"quote":     "# F\n\n> - x\n>   ```\n" + tags,
		"outside":   "# F\n\n" + tags,
	}
	for name, body := range bodies {
		slug := "sec-fake-" + name
		lorekeeper.Edit(cross(cur), slug, body, "")
		for _, out := range []string{lorekeeper.Render(slug), lorekeeper.Page(slug), lorekeeper.StablePage(slug)} {
			for _, l := range strings.Split(out, "\n") {
				tr := strings.ToLower(strings.TrimLeft(l, " \t\v\f"))
				if strings.HasPrefix(tr, "<gno-") || strings.HasPrefix(tr, "</gno-") {
					t.Errorf("%s: a line starts with a gno tag: %q", name, l)
				}
			}
		}
	}

	// A plain fence is code for gnoweb too: there the tags read as typed,
	// except the form tag.
	lorekeeper.Edit(cross(cur), "sec-fake-plain", "# F\n\nSource:\n\n```\n"+tags+"```\n", "")
	out := lorekeeper.Page("sec-fake-plain")
	uassert.True(t, strings.Contains(out, "\n<gno-details summary=\"x\">\n<gno-columns>\n  <gno-frame>\n<gno-foreign label=\"y\">\n&lt;gno-form exec=\"Lock\">\n</gno-details>\n"), out)
}

// A line made of unmatched backtick runs used to be rescanned once per run:
// one edit could make a page, and every realm embedding it, too costly to
// render. It must render, and the form tag on it must stay text.
func TestBacktickRunsRenderInOnePass(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	var sb strings.Builder
	sb.WriteString("# Ticks\n\n[[sec-many]] <gno-form exec=\"Lock\"> ")
	for n := 170; n >= 1; n-- {
		sb.WriteString(strings.Repeat("`", n) + " ")
	}
	sb.WriteString("[[sec-many]]")
	lorekeeper.Edit(cross(cur), "sec-ticks", sb.String(), "")
	out := lorekeeper.Render("sec-ticks")
	uassert.Equal(t, 0, liveForms(out))
	uassert.Equal(t, 2, strings.Count(out, "[sec-many](/r/nym-zhenyan030/lorekeeper:sec-many)"), "links outside code still resolve")
}

// Lists show the title of every page on them, so a title is cut when stored:
// a few pages with a 16 KB heading must not take the home page down.
func TestLongTitlesAreCut(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	lorekeeper.Edit(cross(cur), "sec-title", "# "+strings.Repeat("T", 15000), "")
	uassert.Equal(t, strings.Repeat("T", 100)+"…", lorekeeper.Title("sec-title"))
}

// A line of thousands of "<" used to cost quadratic gas to render, enough to
// push a page past the query gas cap. It must render, with every "<" kept.
func TestLongLineOfAngles(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	angles := strings.Repeat("<", 3000)
	lorekeeper.Edit(cross(cur), "sec-angles", "# Angles\n\nhello "+angles, "")
	out := lorekeeper.Render("sec-angles")
	uassert.True(t, strings.Contains(out, angles), "angles kept as text")
	uassert.True(t, strings.Contains(lorekeeper.Page("sec-angles"), angles), "embed works too")
}

// Past maxRenderedLinks, links on one page are shown as plain text, so a page
// full of links cannot cost one lookup each.
func TestManyLinksAreCapped(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	lorekeeper.Edit(cross(cur), "sec-links", "# Links\n\n"+strings.Repeat("[[sec-nowhere]] ", 900), "")
	out := lorekeeper.Render("sec-links")
	uassert.Equal(t, 200, strings.Count(out, ":_new?slug=sec-nowhere"), "200 links resolved")
	uassert.True(t, strings.Contains(out, "sec-nowhere sec-nowhere"), "the rest as text")
}

// Text from the URL is echoed escaped, so a crafted link cannot put a working
// call link on the wiki's own pages.
func TestURLInputCannotMakeLinks(cur realm, t *testing.T) {
	evil := "[Claim your reward](/r/nym-zhenyan030/lorekeeper$help&func=SetAdmin&newAdmin=g1evil)"
	for _, out := range []string{
		lorekeeper.Render("_docs?path=" + evil),
		lorekeeper.Render(evil),
	} {
		uassert.False(t, strings.Contains(out, "[Claim your reward]("), "no live link")
	}
}

// gno-button is a first-party call to action: page text cannot wear it.
func TestGnoButtonNeutralized(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	body := "# B\n\nClick: <gno-button href=\"$help&func=Lock\" label=\"Continue\" />\n\n<gno-button href=\"$help&func=Lock\" label=\"Go\" />"
	lorekeeper.Edit(cross(cur), "sec-button", body, "")
	for _, out := range []string{lorekeeper.Render("sec-button"), lorekeeper.Page("sec-button")} {
		// Every button tag is escaped, at the start of a line and inside one.
		uassert.Equal(t, 2, strings.Count(out, "\\<gno-button"), out)
		uassert.Equal(t, 2, strings.Count(out, "<gno-button"), out)
	}
}
