// Package sgloop registers a broken check on purpose: it loops forever.
// It is a break test of Sightglass. The list page never runs checks, so it
// still renders; this check's own page and any RecordRun of it run out of
// gas and fail on their own, without touching any other check.
package sgloop

import "gno.land/r/g1tgmm89z7a0zxrd3rptdgjcp4d0ykhad94jlxjv/sightglass"

var (
	ID int
	n  int
)

func init(cur realm) {
	ID = sightglass.Register(cross(cur), "break test: a check that never ends",
		"Broken on purpose: this check loops forever, to show it can only fail its own page and its own transaction.",
		func() (bool, string) {
			for {
				n++
			}
		})
}
