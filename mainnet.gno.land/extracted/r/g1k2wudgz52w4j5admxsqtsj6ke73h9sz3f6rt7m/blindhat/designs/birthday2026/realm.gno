package birthday2026

import (
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/design/v1"
	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/ornament/v1"

	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/blindhat/v1"
)

// The birthday design, registered in blindhat after deployment with
// AddOccasion("birthday", …) and AddDesign("birthday-2026", <this path>, …).
// It draws keepsakes from what blindhat.KeepsakeInput gives it, so its
// pictures change with the holder's live charms and facts.

var self string // this realm's path

func init(cur realm) { self = cur.PkgPath() }

// art is built when needed, so the realm stores no function values.
func art() design.Art {
	return design.Art{ID: ID, Occasion: "birthday", Themes: themes(), Render: draw, Traits: traitsOf}
}

// Render answers the design contract: keepsake/<tid>.svg and .json,
// themes.json and preview/<theme>.svg.
func Render(path string) string {
	return design.Serve(path, self, art(), func(tid string) ornament.Input { return blindhat.KeepsakeInput(tid) }, nil)
}
