package releases

import (
	"strconv"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/kit/ui/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/md/v0"
	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/realmpath/v0"
	"chain/runtime"
)

// untrusted-render: every owner string is escaped by p/moul/releases where it builds the markdown, and project names are a-z0-9- checked at write time

// Render serves the index of projects at "", a project's stage homepage at
// "<project>", and one release at "<project>/<version>". Every owner string is
// escaped by the library, which is where the markdown is built.
func Render(path string) string {
	req := realmpath.Parse(path)
	name := req.PathPart(0)
	if name == "" {
		return renderIndex()
	}
	e := lookup(name)
	if e == nil {
		return ui.Empty("No such project.")
	}
	height := runtime.ChainHeight()
	if v := req.PathPart(1); v != "" {
		return e.project.RenderRelease(v, height) + "\n" + md.Link("All versions", StageURL(name)) + "\n"
	}
	return e.project.RenderStage(height, func(v string) string { return StageURL(name) + "/" + v })
}

func renderIndex() string {
	out := md.H1("Releases") + "\n"
	out += "Which version of each project is the latest, and what the others may still do. " +
		"A version asks this realm on every write and every render.\n\n"
	t := ui.NewTable("project", "latest", "versions", "owner")
	for i := 0; i < projects.Size(); i++ {
		name, v := projects.GetByIndex(i)
		e := v.(*entry)
		latest := "none"
		if r, ok := e.project.Latest(); ok {
			latest = md.Link(r.Version, r.Link())
		}
		t.Row(md.Link(name, StageURL(name)), latest, strconv.Itoa(e.project.Size()), ui.Addr(e.owner))
	}
	return out + t.OrEmpty("No projects yet.")
}
