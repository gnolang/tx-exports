// Package tips shows a "Gno tip of the block" taken live from the
// Lorekeeper wiki. It stores no text of its own: each tip is a section of
// a wiki page, read with lorekeeper.StableSection when the page is rendered.
// When the community improves that section and the wiki's admin or the
// page's maintainer has checked the new revision, this realm shows the new
// text, with nothing to redeploy.
//
// It exists to show how any realm can embed living documentation safely:
// it shows only the revision someone trusted vouched for, and it puts the
// text in gnoweb's sandbox for Markdown a realm did not write.
package tips

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/foreign/v0"
	"gno.land/r/nym-zhenyan030/lorekeeper"
)

// wikiURL is where the wiki is served by gnoweb.
const wikiURL = "/r/nym-zhenyan030/lorekeeper"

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

// Tip returns the Markdown of tip n (0-based), read live from the stable
// revision of its wiki page, or "" if n is out of range, the page has no
// stable revision, or the section no longer exists in it.
func Tip(n int) string {
	if n < 0 || n >= len(tips) {
		return ""
	}
	return lorekeeper.StableSection(tips[n].Slug, tips[n].Heading)
}

// Count returns the number of tips.
func Count() int { return len(tips) }

// Render serves:
//
//	""      the tip for the current block
//	"<n>"   tip n
//	"all"   every tip, with links
//	"how"   how this realm embeds the wiki
//	"about" this realm's own community docs, read from the wiki
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch path {
	case "":
		return renderTip(int(runtime.ChainHeight() % int64(len(tips))), true)
	case "all":
		return renderAll()
	case "how":
		return renderHow()
	case "about":
		return renderAbout()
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
	stable := lorekeeper.StableRev(t.Slug)
	if body == "" {
		sb.WriteString("> [!WARNING]\n> This tip has no reviewed text right now: its section was renamed or removed on the wiki, or the page has no stable revision. ")
		sb.WriteString("[Open the page](" + wikiURL + ":" + t.Slug + ") to read it, and fix the tip list if you can.\n\n")
	} else {
		// The text was written by wiki editors, not by this realm. The wiki
		// already sanitized it; the sandbox also keeps it apart from the
		// rest of this page.
		sb.WriteString(foreign.ForeignWithLabel("From the Lorekeeper wiki: "+t.Slug+" r"+strconv.Itoa(stable), body))
	}
	sb.WriteString("---\n\n")
	sb.WriteString("From **[" + escapeLabel(lorekeeper.Title(t.Slug)) + "](" + wikiURL + ":" + t.Slug + ")** on Lorekeeper, the community-edited Gno wiki. ")
	sb.WriteString("This text is read from the wiki every time this page renders: ")
	sb.WriteString("[improve it](" + wikiURL + ":" + t.Slug + "/edit), and once the wiki's admin has checked your revision the tip changes here too.\n\n")
	rev, checks, flags := lorekeeper.Status(t.Slug)
	switch {
	case flags > 0:
		sb.WriteString("> [!WARNING]\n> ⚠ Readers flagged r" + strconv.Itoa(rev) + " of this page as outdated or wrong. [Read why](" + wikiURL + ":" + t.Slug + ").\n\n")
	case stable > 0 && stable < rev:
		sb.WriteString("_Shown: r" + strconv.Itoa(stable) + ", the stable revision. The page has [newer edits](" + wikiURL + ":" + t.Slug + "/diff/" + strconv.Itoa(stable) + "/" + strconv.Itoa(rev) + ") nobody trusted has reviewed yet._\n\n")
	case checks > 0:
		sb.WriteString("_✔ " + strconv.Itoa(checks) + " reader(s) checked r" + strconv.Itoa(rev) + " of this page._\n\n")
	}
	next := (n + 1) % len(tips)
	sb.WriteString("[Next tip →](" + self() + ":" + strconv.Itoa(next) + ") · [All tips](" + self() + ":all) · [How this works](" + self() + ":how)\n")
	return sb.String()
}

func renderAll() string {
	var sb strings.Builder
	sb.WriteString("# All Gno tips\n\n")
	sb.WriteString("Each tip is a section of a page on [Lorekeeper](" + wikiURL + "), read live.\n\n")
	for i, t := range tips {
		sb.WriteString(strconv.Itoa(i+1) + ". [" + t.Heading + "](" + self() + ":" + strconv.Itoa(i) + ") — from [" + t.Slug + "](" + wikiURL + ":" + t.Slug + ")\n")
	}
	sb.WriteString("\n[Tip of the block](" + self() + ")\n")
	return sb.String()
}

const howText = "# How this realm embeds the wiki\n\n" +
	"This realm stores no tips. It imports the wiki realm and asks it for one section of a page at render time:\n\n" +
	"```go\n" +
	"import (\n" +
	"\t\"gno.land/p/nt/markdown/foreign/v0\"\n" +
	"\t\"gno.land/r/nym-zhenyan030/lorekeeper\"\n" +
	")\n\n" +
	"func Tip(n int) string {\n" +
	"\treturn lorekeeper.StableSection(tips[n].Slug, tips[n].Heading)\n" +
	"}\n\n" +
	"// in Render:\n" +
	"out += foreign.ForeignWithLabel(\"From the Lorekeeper wiki\", Tip(n))\n" +
	"```\n\n" +
	"Three things keep text written by anyone from harming this page:\n\n" +
	"1. `lorekeeper.StableSection` returns the section from the page's **stable revision**: the latest one the wiki's admin or the page's maintainer wrote or checked. An edit made a block ago is not shown here until someone trusted has read it. `lorekeeper.Section` returns the newest revision instead.\n" +
	"2. The wiki passes the text through the chain's sanitizer for user Markdown (`p/nt/markdown/sanitize`), so it cannot plant a transaction form or a button in this realm, or swallow what this page prints after it.\n" +
	"3. `foreign.ForeignWithLabel` puts it in gnoweb's sandbox for Markdown a realm did not write: the box around the tip.\n\n" +
	"These are plain read functions, so no transaction or `cross` is needed. `lorekeeper.StablePage(slug)` returns a whole page the same way.\n\n"

func renderHow() string {
	return howText + "[Tip of the block](" + self() + ") · [About this realm](" + self() + ":about) · [Source](" + self() + "$source)\n"
}

// renderAbout shows this realm's own docs page from the wiki: the docs live
// with the community, the realm only displays them.
func renderAbout() string {
	const path = "gno.land/r/nym-zhenyan030/tips"
	doc := lorekeeper.Doc(path)
	if doc == "" {
		return "# About this realm\n\nNobody has written its docs yet. [Start them on the wiki](" + lorekeeper.DocURL(path) + ").\n"
	}
	return doc + "\n\n---\n\n_These docs are the page [" + strings.TrimPrefix(path, "gno.land/") + "](" + lorekeeper.DocURL(path) +
		") on Lorekeeper, read live with `lorekeeper.Doc(\"" + path + "\")`. [Improve them](" + lorekeeper.DocURL(path) + "/edit)._\n\n[Tip of the block](" + self() + ")\n"
}

// self is this realm's gnoweb path.
func self() string { return "/r/nym-zhenyan030/tips" }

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
