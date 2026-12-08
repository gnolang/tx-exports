// Package gnotips shows a "Gno tip of the block" taken live from the
// Commonplace wiki. It stores no text of its own: each tip is a section of
// a wiki page, read with wiki.Section when the page is rendered. When the
// community fixes or improves that section, this realm shows the new text
// at once, with nothing to redeploy.
//
// It exists to show how any realm can embed living documentation.
package gnotips

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/r/nym-zhenyan030/wiki/v2"
)

// wikiURL is where the wiki is served by gnoweb.
const wikiURL = "/r/nym-zhenyan030/wiki/v2"

// tip names a section of a wiki page.
type tip struct {
	Slug    string
	Heading string
}

var tips = []tip{
	{"go-gotchas", "No concurrency"},
	{"go-gotchas", "Globals are state"},
	{"go-gotchas", "Determinism"},
	{"go-gotchas", "Deployed code is permanent"},
	{"interrealm-cheat-sheet", "Who called me?"},
	{"interrealm-cheat-sheet", "Package paths moved"},
	{"realm-security", "Forms planted in user text"},
	{"storing-data", "TL;DR"},
	{"storing-data", "Keep state small"},
	{"coins-and-banker", "TL;DR"},
	{"coins-and-banker", "Common mistakes"},
	{"render-patterns", "Rules"},
	{"solidity-to-gno", "Differences that bite"},
	{"after-deploy", "Checklist"},
}

// Tip returns the Markdown of tip n (0-based), read live from the wiki, or
// "" if n is out of range or the wiki section no longer exists.
func Tip(n int) string {
	if n < 0 || n >= len(tips) {
		return ""
	}
	return wiki.Section(tips[n].Slug, tips[n].Heading)
}

// Count returns the number of tips.
func Count() int { return len(tips) }

// Render serves:
//
//	""      the tip for the current block
//	"<n>"   tip n
//	"all"   every tip, with links
//	"how"   how this realm embeds the wiki
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch path {
	case "":
		return renderTip(int(runtime.ChainHeight() % int64(len(tips))), true)
	case "all":
		return renderAll()
	case "how":
		return renderHow()
	}
	n, err := strconv.Atoi(path)
	if err != nil || n < 0 || n >= len(tips) {
		return "# Not found\n\n[All tips](" + self() + ":all)\n"
	}
	return renderTip(n, false)
}

func renderTip(n int, ofTheBlock bool) string {
	t := tips[n]
	var sb strings.Builder
	if ofTheBlock {
		sb.WriteString("# 💡 Gno tip of block " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")
	} else {
		sb.WriteString("# 💡 Gno tip " + strconv.Itoa(n+1) + " of " + strconv.Itoa(len(tips)) + "\n\n")
	}
	body := Tip(n)
	if body == "" {
		sb.WriteString("> [!WARNING]\n> This tip's section was renamed or removed on the wiki. ")
		sb.WriteString("[Open the page](" + wikiURL + ":" + t.Slug + ") to read it, and fix the tip list if you can.\n\n")
	} else {
		sb.WriteString(body + "\n\n")
	}
	sb.WriteString("---\n\n")
	sb.WriteString("From **[" + escapeLabel(wiki.Title(t.Slug)) + "](" + wikiURL + ":" + t.Slug + ")** on Commonplace, the community-edited Gno wiki. ")
	sb.WriteString("This text is read from the wiki every time this page renders: ")
	sb.WriteString("[improve it](" + wikiURL + ":" + t.Slug + "/edit) and the tip changes here too.\n\n")
	next := (n + 1) % len(tips)
	sb.WriteString("[Next tip →](" + self() + ":" + strconv.Itoa(next) + ") · [All tips](" + self() + ":all) · [How this works](" + self() + ":how)\n")
	return sb.String()
}

func renderAll() string {
	var sb strings.Builder
	sb.WriteString("# All Gno tips\n\n")
	sb.WriteString("Each tip is a section of a page on [Commonplace](" + wikiURL + "), read live.\n\n")
	for i, t := range tips {
		sb.WriteString(strconv.Itoa(i+1) + ". [" + t.Heading + "](" + self() + ":" + strconv.Itoa(i) + ") — from [" + t.Slug + "](" + wikiURL + ":" + t.Slug + ")\n")
	}
	sb.WriteString("\n[Tip of the block](" + self() + ")\n")
	return sb.String()
}

const howText = "# How this realm embeds the wiki\n\n" +
	"This realm stores no tips. It imports the wiki realm and asks it for one section of a page at render time:\n\n" +
	"```go\n" +
	"import \"gno.land/r/nym-zhenyan030/wiki/v2\"\n\n" +
	"func Tip(n int) string {\n" +
	"\treturn wiki.Section(tips[n].Slug, tips[n].Heading)\n" +
	"}\n" +
	"```\n\n" +
	"`wiki.Section` is a plain read function, so no transaction or `cross` is needed. " +
	"It returns the section's Markdown with gnoweb form tags neutralized, so text written by anyone on the wiki " +
	"cannot plant a transaction form in this realm. `wiki.Page(slug)` returns a whole page the same way.\n\n" +
	"Embed a section in your own realm the same way and your users always see the current version, kept up to date by the community.\n\n"

func renderHow() string {
	return howText + "[Tip of the block](" + self() + ") · [Source](" + self() + "$source)\n"
}

// self is this realm's gnoweb path.
func self() string { return "/r/nym-zhenyan030/gnotips" }

// escapeLabel makes text written on the wiki safe inside a link label.
// Page titles are written by anyone, so they must not be able to close the
// label and start a link of their own.
func escapeLabel(s string) string {
	return strings.NewReplacer(
		"\\", "\\\\",
		"`", "\\`",
		"[", "\\[",
		"]", "\\]",
		"<", "&lt;",
		"\n", " ",
	).Replace(s)
}
