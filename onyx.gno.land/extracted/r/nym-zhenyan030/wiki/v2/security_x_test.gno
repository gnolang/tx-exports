package wiki_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/wiki/v2"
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
		wiki.Edit(cross(cur), "sec-"+slug, body, "")
		slug = "sec-" + slug
		uassert.Equal(t, 0, liveForms(wiki.Render(slug)), slug+": page view")
		uassert.Equal(t, 0, liveForms(wiki.Render(slug+"/rev/1")), slug+": revision view")
		// The raw view is left out on purpose: it shows the exact text
		// inside a top-level fence that the wiki writes itself, longer than
		// any backtick run in the body, so the body cannot end it.
		uassert.Equal(t, 0, liveForms(wiki.Page(slug)), slug+": Page")
		uassert.Equal(t, 0, liveForms(wiki.PageAt(slug, 1)), slug+": PageAt")
		uassert.Equal(t, 0, liveForms(wiki.Section(slug, "S")), slug+": Section")
		// The exact text is still there for whoever needs it.
		uassert.Equal(t, body, wiki.Source(slug))
	}
	// The edit view has exactly one form: the wiki's own.
	uassert.Equal(t, 1, liveForms(wiki.Render("sec-indented-fence/edit")))
}

func TestBackslashCannotUnescape(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	evil := `\[click\](/r/x$help&func=SetAdmin)`
	wiki.Edit(cross(cur), "sec-escape", "# "+evil+"\n\nbody", evil)
	want := `\\\[click\\\](/r/x$help&func=SetAdmin)`
	for _, path := range []string{"", "sec-escape/history", "sec-escape/edit", "_llms"} {
		out := wiki.Render(path)
		uassert.True(t, strings.Contains(out, want), path+" escapes the backslash")
		// An escaped backslash followed by a bare bracket would be a link.
		rest := strings.ReplaceAll(out, `\\\[click`, "")
		uassert.False(t, strings.Contains(rest, `\\[click`), path+" has no live bracket")
	}
}

func TestListsArePaginated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(mallory))
	for i := 0; i < 55; i++ {
		testing.SkipHeights(100) // stay under the rate limit
		wiki.Edit(cross(cur), "sec-many", "# Many\n\nversion "+strings.Repeat("x", i+1), "")
	}
	first := wiki.Render("sec-many/history")
	uassert.True(t, strings.Contains(first, "[r55]("), "newest row on page 1")
	uassert.False(t, strings.Contains(first, "[r5]("), "old rows not on page 1")
	uassert.True(t, strings.Contains(first, "page 1 of 2"), first)
	second := wiki.Render("sec-many/history?page=2")
	uassert.True(t, strings.Contains(second, "[r5]("), "old rows on page 2")
	uassert.False(t, strings.Contains(second, "[r55]("), "newest row not on page 2")
}
