package releases

import (
	"strconv"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/pausable/v0"
)

// Policy is what a release's status means for the realm that is that release,
// at block height `height`, as a p/moul/pausable State:
//
//	Draft, Prerelease, Supported, Latest  running
//	Deprecated                            running until its sunset, read-only from it
//	Yanked, Vulnerable                    paused
//
// It is a pure function of the stored status and the height, so a deprecated
// version goes read-only at its sunset block with no transaction from anyone.
// An unknown status fails closed, like pausable.MustParse.
func Policy(r Release, height int64) pausable.State {
	switch r.Status {
	case Draft, Prerelease, Supported, Latest:
		return pausable.State{}
	case Deprecated:
		if r.Sunset > 0 && height >= r.Sunset {
			return pausable.State{Level: pausable.ReadOnly, Reason: reasonOr(r, "deprecated since block "+strconv.FormatInt(r.Sunset, 10))}
		}
		return pausable.State{Level: pausable.Running, Reason: reasonOr(r, "deprecated")}
	case Yanked:
		return pausable.State{Level: pausable.Paused, Reason: reasonOr(r, "yanked")}
	default:
		return pausable.State{Level: pausable.Paused, Reason: reasonOr(r, "vulnerable")}
	}
}

func reasonOr(r Release, fallback string) string {
	if r.Reason != "" {
		return r.Reason
	}
	return fallback
}

// State is Policy for the release published at pkgPath. A path this project
// does not list is running: being unlisted is not a reason to stop, and a
// registry that paused whatever it had not heard of would let a typo take a
// realm down.
func (p *Project) State(pkgPath string, height int64) pausable.State {
	r, ok := p.ByPath(pkgPath)
	if !ok {
		return pausable.State{}
	}
	return Policy(r, height)
}

// AssertWritable aborts unless the release at pkgPath may still be written to
// at this height. A version puts it at the top of every state-changing
// function.
func (p *Project) AssertWritable(pkgPath string, height int64) {
	p.State(pkgPath, height).AssertWritable()
}
