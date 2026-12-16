package lorekeeper_test

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

var erStranger = testutils.TestAddress("er-stranger")

const erPage = `# Common Gno errors and fixes

## Compile errors

### ` + "`assignment mismatch: 2 variables but t.Get returns 1 value`" + `

avl.Tree.Get returns one value: write v := tree.Get(k).

### ` + "`not enough arguments in call to alpha.Inc` … `want (alpha.realm)`" + `

Call it as alpha.Inc(cross(cur)).

### ` + "`gas used (2001101) exceeds tx's gas wanted (1000000) during operation: WriteFlat`" + `

Raise -gas-wanted.

` + "```" + `
### ` + "`not a heading: inside code`" + `
` + "```" + `
`

// The lookup matches the real error, whose names and numbers differ from the
// example in the heading, and shows the fix from the stable revision.
func TestErrorLookup(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	lorekeeper.Edit(cross(cur), "common-errors", erPage, "seed")

	out := lorekeeper.Render("_errors?q=assignment+mismatch:+2+variables+but+posts.Get+returns+1+value")
	uassert.True(t, strings.Contains(out, "write v := tree.Get(k)"), out)
	uassert.True(t, strings.Contains(out, "the stable revision"), out)
	uassert.False(t, strings.Contains(out, "Raise -gas-wanted"), out)

	// Passed unescaped, the way an agent often does, with a "%" that breaks
	// url.ParseQuery.
	out = lorekeeper.Render("_errors?q=gas used (5000000) exceeds tx's gas wanted (3000000) during operation: DepthSet 100%")
	uassert.True(t, strings.Contains(out, "Raise -gas-wanted"), out)

	out = lorekeeper.Render("_errors?q=not enough arguments in call to counter.Increment\n\thave ()\n\twant (counter.realm)")
	uassert.True(t, strings.Contains(out, "cross(cur)"), out)

	// Headings inside code blocks are not entries.
	out = lorekeeper.Render("_errors?q=not a heading: inside code")
	uassert.True(t, strings.Contains(out, "No known fix matches this error yet"), out)

	// No query: the form only. The form survives, the query is escaped.
	out = lorekeeper.Render("_errors")
	uassert.True(t, strings.Contains(out, "<gno-form path=\"_errors\">"), out)
	out = lorekeeper.Render("_errors?q=x\"+/><gno-form+exec=\"SetAdmin\">")
	uassert.False(t, strings.Contains(out, "<gno-form exec"), out)
}

// An entry a stranger adds is found too, once the stable revision has no
// match, but the answer says nobody trusted has reviewed it.
func TestErrorLookupUnreviewed(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(lorekeeper.Admin()))
	if !lorekeeper.Exists("common-errors") {
		lorekeeper.Edit(cross(cur), "common-errors", erPage, "seed")
	}
	testing.SetRealm(testing.NewUserRealm(erStranger))
	lorekeeper.Edit(cross(cur), "common-errors", lorekeeper.Source("common-errors")+
		"\n### `mempackage has unsorted files`\n\nSort the files by name.\n", "add an error")

	out := lorekeeper.Render("_errors?q=mempackage \"gno.land/r/x/app\" has unsorted files")
	uassert.True(t, strings.Contains(out, "Sort the files by name."), out)
	uassert.True(t, strings.Contains(out, "nobody trusted has reviewed"), out)

	// A known error still comes from the stable revision.
	out = lorekeeper.Render("_errors?q=assignment mismatch: 2 variables but m.Get returns 1 value")
	uassert.True(t, strings.Contains(out, "the stable revision"), out)
}
