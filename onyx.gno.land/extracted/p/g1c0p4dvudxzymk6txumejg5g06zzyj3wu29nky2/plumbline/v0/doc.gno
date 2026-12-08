// Package plumbline checks the markdown that a realm returns from Render.
//
// A realm's Render function is its public face: gnoweb draws whatever string
// comes back. Mistakes in that string are silent. A table with a short
// delimiter row turns into plain text, a link to "/r/Demo/Counter" goes
// nowhere, a code fence that is never closed swallows the rest of the page,
// and the old "|||" column separator no longer splits columns at all.
//
// Plumbline lints a markdown string against a short list of rules taken from
// how gnoweb renders pages (see Rules) and returns a Report. It also ships
// test helpers so a realm can keep its Render output honest in its own tests:
//
//	func TestRenderIsClean(t *testing.T) {
//		plumbline.AssertClean(t, Render(""))
//		plumbline.AssertGolden(t, Render("about"), wantAbout)
//	}
//
// The linter is a line scanner, not a full markdown parser. It is written to
// have few false alarms rather than to catch everything, and each rule says
// why it exists. Rules can be switched off with Options.Disabled.
package plumbline
