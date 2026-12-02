package releases

import (
	"gno.land/p/nt/bptree/v0"
)

// Project is a changelog: the releases of one thing, in the order they were
// listed, each findable by version and by package path.
//
// It holds no owner. Who may write is the storing realm's question, and the
// library stays usable by a realm with one owner, a DAO, or none.
type Project struct {
	name        string
	description string
	byVersion   *bptree.BPTree // version -> *Release
	byPath      *bptree.BPTree // package path -> version
	order       []string       // versions, in the order they were added
}

// NewProject opens an empty changelog.
func NewProject(name, description string) (*Project, error) {
	if !ValidName(name) {
		return nil, ErrInvalidName
	}
	if !validText(description, MaxDescriptionLen, false) {
		return nil, ErrInvalidText
	}
	return &Project{
		name:        name,
		description: description,
		// Releases are never removed, so the fanout that wins for a tree that
		// only grows (EFFECTIVE_GNO.md 2.5).
		byVersion: bptree.NewBPTreeN(128),
		byPath:    bptree.NewBPTreeN(128),
	}, nil
}

func (p *Project) Name() string        { return p.name }
func (p *Project) Description() string { return p.description }
func (p *Project) Size() int           { return len(p.order) }

// SetDescription replaces the one-line description.
func (p *Project) SetDescription(d string) error {
	if !validText(d, MaxDescriptionLen, false) {
		return ErrInvalidText
	}
	p.description = d
	return nil
}

// Add lists a release. Version and package path are both keys and neither can
// be listed twice: a version that pointed at different code later would be a
// lie told to everyone who pinned it.
func (p *Project) Add(version, pkgPath, url, notes string, status Status, height int64) error {
	switch {
	case !ValidVersion(version):
		return ErrInvalidVersion
	case !ValidPkgPath(pkgPath):
		return ErrInvalidPkgPath
	case !validURL(url) || !validText(notes, MaxNotesLen, true):
		return ErrInvalidText
	case !status.Storable():
		return ErrInvalidStatus
	case p.byVersion.Has(version):
		return ErrVersionExists
	case p.byPath.Has(pkgPath):
		return ErrPathExists
	}
	r := &Release{
		Version:    version,
		PkgPath:    pkgPath,
		URL:        url,
		Notes:      notes,
		Status:     status,
		ReleasedAt: height,
	}
	p.byVersion.Set(version, r)
	p.byPath.Set(pkgPath, version)
	p.order = append(p.order, version)
	return nil
}

func (p *Project) get(version string) *Release {
	r, _ := p.byVersion.Get(version).(*Release)
	return r
}

// SetStatus moves a release to any storable status, with the reason readers
// will see. A yanked release is final, and a vulnerable one can only be
// yanked: neither can be made safe again, because its code cannot change.
// Setting Deprecated this way clears any sunset; Deprecate sets one.
func (p *Project) SetStatus(version string, s Status, reason string) error {
	return p.setStatus(version, s, reason, 0)
}

// Deprecate marks a release deprecated. It keeps working, with a banner, until
// block height sunset, and is read-only from then on. sunset 0 means never.
func (p *Project) Deprecate(version, reason string, sunset int64) error {
	if sunset < 0 {
		return ErrInvalidSunset
	}
	return p.setStatus(version, Deprecated, reason, sunset)
}

// Yank withdraws a release. It stays listed; every write to it is refused.
func (p *Project) Yank(version, reason string) error {
	return p.setStatus(version, Yanked, reason, 0)
}

func (p *Project) setStatus(version string, s Status, reason string, sunset int64) error {
	if !s.Storable() {
		return ErrInvalidStatus
	}
	if !validText(reason, MaxReasonLen, false) {
		return ErrInvalidText
	}
	r := p.get(version)
	if r == nil {
		return ErrNotFound
	}
	if r.Status == Yanked {
		return ErrFinal
	}
	if r.Status == Vulnerable && s != Yanked && s != Vulnerable {
		return ErrVulnerableIsFinal
	}
	r.Status = s
	r.Reason = reason
	r.Sunset = sunset
	return nil
}

// SetSuccessor points readers of version at successor instead of at Latest,
// for a line that forked. An empty successor clears it.
func (p *Project) SetSuccessor(version, successor string) error {
	r := p.get(version)
	if r == nil {
		return ErrNotFound
	}
	if successor != "" && (successor == version || p.get(successor) == nil) {
		return ErrNotFound
	}
	r.Successor = successor
	return nil
}

// ByVersion returns a copy of the release listed under version.
func (p *Project) ByVersion(version string) (Release, bool) {
	r := p.get(version)
	if r == nil {
		return Release{}, false
	}
	return *r, true
}

// ByPath returns a copy of the release published at pkgPath.
func (p *Project) ByPath(pkgPath string) (Release, bool) {
	v, ok := p.byPath.Get(pkgPath).(string)
	if !ok {
		return Release{}, false
	}
	return p.ByVersion(v)
}

// Latest is the most recently added Supported release. Order of addition, not
// version order, decides: versions here need not be semver, and an owner who
// lists v2 before backfilling v1 meant v2.
func (p *Project) Latest() (Release, bool) {
	for i := len(p.order) - 1; i >= 0; i-- {
		if r := p.get(p.order[i]); r.Status == Supported {
			return *r, true
		}
	}
	return Release{}, false
}

// IsLatest reports whether pkgPath is this project's Latest.
func (p *Project) IsLatest(pkgPath string) bool {
	l, ok := p.Latest()
	return ok && l.PkgPath == pkgPath
}

// StatusOf is the status a reader sees: the stored one, with Supported
// promoted to Latest for the one release it applies to.
func (p *Project) StatusOf(r Release) Status {
	if r.Status == Supported && p.IsLatest(r.PkgPath) {
		return Latest
	}
	return r.Status
}

// Releases returns copies of every release, newest first.
func (p *Project) Releases() []Release {
	out := make([]Release, 0, len(p.order))
	for i := len(p.order) - 1; i >= 0; i-- {
		out = append(out, *p.get(p.order[i]))
	}
	return out
}
