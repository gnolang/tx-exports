// Package releases is the registry every version of a project asks "am I the
// latest, and if not, what am I allowed to do?".
//
// It stores one p/moul/releases Project per name, each owned by the address
// that opened it, and serves each one's stage homepage at its render path:
// /r/moul/releases/v0:<project>. The library is gno.land/p/moul/releases/v0;
// this realm is its state and its demo.
//
// # The integration, in a version
//
//	import (
//		"chain/runtime/unsafe"
//		reg "gno.land/r/moul/releases/v0"
//	)
//
//	var self = unsafe.CurrentRealm().PkgPath() // computed once, at init
//
//	func Render(path string) string { return reg.Banner("myproject", self) + body(path) }
//	func Post(cur realm, s string) { reg.AssertWritable("myproject", self); … }
//
// The getters take no realm, so a version calls them without crossing. Every
// lookup is scoped by project name, which the version hard-codes: a path is
// only ever judged by the project that names it, so nobody can pause someone
// else's realm by listing its path as yanked in a project of their own.
package releases

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/pausable/v0"
	rel "gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/releases/v0"
	"gno.land/p/nt/bptree/v0"
)

// entry is one project and the one address allowed to change it.
type entry struct {
	project *rel.Project
	owner   address
}

// projects maps a name to its *entry. Projects are never removed, so the
// fanout that wins for a tree that only grows.
var projects = bptree.NewBPTreeN(128)

// stageBase is this realm's own render path, "/r/moul/releases/v0:", computed
// in init. A getter cannot compute it later: called by another realm, a
// borrowed function sees the CALLER as the current realm (AGENTS.md).
var stageBase string

func init() {
	stageBase = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain()) + ":"
	seed()
}

func lookup(name string) *entry {
	e, _ := projects.Get(name).(*entry)
	return e
}

// StageURL is the link to a project's stage homepage.
func StageURL(project string) string { return stageBase + project }

// ---- reads: no realm argument, callable from any version without crossing

// Owner is the address that may change project, or "" when it does not exist.
func Owner(project string) address {
	if e := lookup(project); e != nil {
		return e.owner
	}
	return ""
}

// Status is what project says about the release at pkgPath, with Latest
// computed. ok is false when the project or the path is not listed.
func Status(project, pkgPath string) (rel.Status, bool) {
	e := lookup(project)
	if e == nil {
		return rel.Draft, false
	}
	r, ok := e.project.ByPath(pkgPath)
	if !ok {
		return rel.Draft, false
	}
	return e.project.StatusOf(r), true
}

// IsLatest reports whether pkgPath is project's latest supported release.
func IsLatest(project, pkgPath string) bool {
	e := lookup(project)
	return e != nil && e.project.IsLatest(pkgPath)
}

// Latest returns project's latest supported release.
func Latest(project string) (version, pkgPath string, ok bool) {
	e := lookup(project)
	if e == nil {
		return "", "", false
	}
	r, ok := e.project.Latest()
	return r.Version, r.PkgPath, ok
}

// State is the pause state the release at pkgPath is in at the current block,
// the zero (running) State when it is not listed.
func State(project, pkgPath string) pausable.State {
	e := lookup(project)
	if e == nil {
		return pausable.State{}
	}
	return e.project.State(pkgPath, runtime.ChainHeight())
}

// AssertWritable aborts unless the release at pkgPath still accepts writes:
// it is not yanked, not vulnerable, and not past a deprecation sunset.
func AssertWritable(project, pkgPath string) {
	State(project, pkgPath).AssertWritable()
}

// Banner is the markdown the release at pkgPath prepends to its Render: ""
// for the latest or an unlisted path, a one-paragraph notice otherwise.
func Banner(project, pkgPath string) string {
	e := lookup(project)
	if e == nil {
		return ""
	}
	return e.project.Banner(pkgPath, runtime.ChainHeight(), StageURL(project))
}

// ---- writes: crossing, the project owner only

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("releases: spoofed realm")
	}
	return cur.Previous().Address()
}

// owned returns the project the caller owns, or aborts.
func owned(cur realm, name string) *rel.Project {
	who := caller(cur)
	e := lookup(name)
	if e == nil {
		panic("releases: no such project")
	}
	if e.owner != who {
		panic("releases: not the project owner")
	}
	return e.project
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// NewProject opens a project owned by the caller. First come, first served:
// a name is taken for good, which is why a version names its project in code
// before it ships.
func NewProject(cur realm, name, description string) {
	who := caller(cur)
	if projects.Has(name) {
		panic("releases: project name taken")
	}
	p, err := rel.NewProject(name, description)
	check(err)
	projects.Set(name, &entry{project: p, owner: who})
}

// SetDescription replaces a project's one-line description.
func SetDescription(cur realm, project, description string) {
	check(owned(cur, project).SetDescription(description))
}

// AddRelease lists a version. status is a word: draft, prerelease,
// supported, deprecated, yanked or vulnerable.
func AddRelease(cur realm, project, version, pkgPath, url, notes, status string) {
	p := owned(cur, project)
	st, ok := rel.ParseStatus(status)
	if !ok {
		panic("releases: unknown status " + status)
	}
	check(p.Add(version, pkgPath, url, notes, st, runtime.ChainHeight()))
}

// SetStatus moves a version to a status word, with the reason readers see.
func SetStatus(cur realm, project, version, status, reason string) {
	p := owned(cur, project)
	st, ok := rel.ParseStatus(status)
	if !ok {
		panic("releases: unknown status " + status)
	}
	check(p.SetStatus(version, st, reason))
}

// Deprecate marks a version deprecated: it keeps working, with a banner,
// until block height sunset, and is read-only from then on. 0 is never.
func Deprecate(cur realm, project, version, reason string, sunset int64) {
	check(owned(cur, project).Deprecate(version, reason, sunset))
}

// Yank withdraws a version for good. It stays listed and accepts nothing.
func Yank(cur realm, project, version, reason string) {
	check(owned(cur, project).Yank(version, reason))
}

// SetSuccessor sends readers of version to successor instead of to Latest.
func SetSuccessor(cur realm, project, version, successor string) {
	check(owned(cur, project).SetSuccessor(version, successor))
}

// TransferProject hands a project to another address.
func TransferProject(cur realm, project string, to address) {
	owned(cur, project)
	if !to.IsValid() {
		panic("releases: invalid address")
	}
	lookup(project).owner = to
}
