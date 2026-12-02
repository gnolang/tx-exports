package releases

import (
	"strconv"
	"strings"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
)

// Every string an owner typed (description, notes, reason, URL) is escaped
// here, at the one place markdown is built, because a public registry lets
// anyone open a project. Names, versions and package paths are charset-checked
// at write time and escaped anyway.

func block(h int64) string { return "block " + strconv.FormatInt(h, 10) }

// Banner is the markdown a release prepends to its own Render, or "" when it
// is the Latest or not listed at all. It ends in a blank line, so
//
//	return reg.Banner(self) + body
//
// is the whole integration. stage is the link to the project's stage page, or
// "" to leave it out.
func (p *Project) Banner(pkgPath string, height int64, stage string) string {
	r, ok := p.ByPath(pkgPath)
	if !ok {
		return ""
	}
	st := p.StatusOf(r)
	if st == Latest {
		return ""
	}

	var b strings.Builder
	b.WriteString("> " + st.Emoji() + " **This is " + ui.Inline(r.Version) + " of " + ui.Inline(p.name))
	switch st {
	case Supported:
		b.WriteString(", still supported.**")
	case Draft:
		b.WriteString(", a draft.**")
	case Prerelease:
		b.WriteString(", a prerelease.**")
	default:
		b.WriteString(", " + st.String() + ".**")
	}
	if r.Reason != "" {
		b.WriteString(" " + ui.Inline(r.Reason) + ".")
	}

	switch pol := Policy(r, height); {
	case !pol.AllowsRead():
		b.WriteString(" It accepts nothing.")
	case st == Deprecated && r.Sunset > 0 && height >= r.Sunset:
		b.WriteString(" Read-only since " + block(r.Sunset) + ".")
	case st == Deprecated && r.Sunset > 0:
		b.WriteString(" Read-only from " + block(r.Sunset) + ".")
	}

	if next, ok := p.next(r); ok {
		word := "The latest is "
		if r.Successor != "" {
			word = "Its successor is "
		}
		b.WriteString(" " + word + md.Link(next.Version, next.Link()) + ".")
	}
	if stage != "" {
		b.WriteString(" " + md.Link("All versions", stage) + ".")
	}
	b.WriteString("\n\n")
	return b.String()
}

// next is where a banner sends the reader: the successor when one is set,
// otherwise the Latest, and nowhere when that is the release itself.
func (p *Project) next(r Release) (Release, bool) {
	if r.Successor != "" {
		if s, ok := p.ByVersion(r.Successor); ok {
			return s, true
		}
	}
	l, ok := p.Latest()
	if !ok || l.Version == r.Version {
		return Release{}, false
	}
	return l, true
}

// RenderStage is the project's homepage: the latest release up front, every
// version with its status, then the changelog, newest first. link turns a
// version into the URL of its RenderRelease page, or is nil for none.
func (p *Project) RenderStage(height int64, link func(version string) string) string {
	var b strings.Builder
	b.WriteString(md.H1(ui.Inline(p.name)) + "\n")
	if p.description != "" {
		b.WriteString(ui.Inline(p.description) + "\n\n")
	}

	if l, ok := p.Latest(); ok {
		b.WriteString(Latest.Emoji() + " **Latest: " + md.Link(l.Version, l.Link()) + "** " + md.InlineCode(l.PkgPath) + "\n\n")
	} else {
		b.WriteString(ui.Empty("No supported release yet."))
		b.WriteString("\n")
	}

	b.WriteString(md.H2("Versions") + "\n")
	t := ui.NewTable("version", "status", "package", "listed", "writes", "reason")
	for _, r := range p.Releases() {
		pol := Policy(r, height)
		writes := "yes"
		if !pol.AllowsWrite() {
			writes = "no"
		} else if r.Status == Deprecated && r.Sunset > 0 {
			writes = "until " + block(r.Sunset)
		}
		version := ui.Cell(r.Version)
		if link != nil {
			version = md.Link(r.Version, link(r.Version))
		}
		t.Row(version, p.StatusOf(r).Label(), md.Link(strings.TrimPrefix(r.PkgPath, pathDomain), r.Link()), block(r.ReleasedAt), writes, ui.Cell(r.Reason))
	}
	b.WriteString(t.OrEmpty("No releases listed."))
	b.WriteString("\n")

	b.WriteString(md.H2("Changelog") + "\n")
	if p.Size() == 0 {
		b.WriteString(ui.Empty("Nothing yet."))
	}
	for _, r := range p.Releases() {
		b.WriteString(md.H3(ui.Inline(r.Version) + " " + p.StatusOf(r).Emoji()) + "\n")
		b.WriteString(renderNotes(r.Notes))
	}
	return b.String()
}

// RenderRelease is one version's page: its status, what that means for
// writes at this height, where it lives, and its notes.
func (p *Project) RenderRelease(version string, height int64) string {
	r, ok := p.ByVersion(version)
	if !ok {
		return ui.Empty("No such version.")
	}
	st := p.StatusOf(r)
	pol := Policy(r, height)

	var b strings.Builder
	b.WriteString(md.H1(ui.Inline(p.name) + " " + ui.Inline(r.Version)) + "\n")
	items := []string{
		"status: " + st.Label(),
		"package: " + md.Link(strings.TrimPrefix(r.PkgPath, pathDomain), r.Link()),
		"listed at " + block(r.ReleasedAt),
		"writes: " + pol.Level.String(),
	}
	if r.Reason != "" {
		items = append(items, "reason: "+ui.Inline(r.Reason))
	}
	if r.Status == Deprecated && r.Sunset > 0 {
		items = append(items, "read-only from "+block(r.Sunset))
	}
	if next, ok := p.next(r); ok {
		items = append(items, "next: "+md.Link(next.Version, next.Link()))
	}
	b.WriteString(md.BulletList(items))
	b.WriteString("\n")
	b.WriteString(md.H2("Notes") + "\n")
	b.WriteString(renderNotes(r.Notes))
	return b.String()
}

// renderNotes turns a changelog entry into a bullet list, one item per
// non-empty line, a leading "- " or "* " dropped since the list adds its own.
func renderNotes(notes string) string {
	var items []string
	for _, line := range strings.Split(notes, "\n") {
		line = strings.TrimSpace(line)
		line = strings.TrimPrefix(strings.TrimPrefix(line, "- "), "* ")
		if line != "" {
			items = append(items, ui.Inline(line))
		}
	}
	if len(items) == 0 {
		return ui.Empty("No notes.") + "\n"
	}
	return md.BulletList(items) + "\n"
}
