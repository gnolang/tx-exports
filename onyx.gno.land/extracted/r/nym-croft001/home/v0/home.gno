// Package home is a Mode B graduated standalone homepage realm.
// It imports Croft's pure library and stateful widget adapters directly —
// without importing the Croft host realm — proving every Croft widget is
// composable across any Gno realm.
package home

import (
	"gno.land/p/nym-croft001/croftkit/v0"
	"gno.land/r/nym-croft001/feed/v0"
	"gno.land/r/nym-croft001/guestbook/v0"
	"gno.land/r/nym-croft001/tipjar/v0"
)

const (
	ownerAddr = address("g12q0hsqt0pkmdmzrqjmmesqt0j4a6c6n2752gun")
	pagePath  = "gno.land/r/nym-croft001/home/v0"
)

func Render(_ string) string {
	ctx := func(cfg string) croftkit.RenderCtx {
		return croftkit.RenderCtx{
			Owner:    ownerAddr,
			Handle:   "nym-croft001",
			Cfg:      cfg,
			Theme:    "ember",
			PagePath: pagePath,
		}
	}

	return "# 🔥 Croft Team — Mode B Graduated Realm\n\n" +
		croftkit.BioWidget{}.Render(ctx("Standalone Gno realm composing Croft's reusable widgets directly in ~15 lines.")) + "\n\n" +
		croftkit.LinksWidget{}.Render(ctx("GitHub=https://github.com/deyoungjohn/croft ; Gno.land=https://gno.land")) + "\n" +
		feed.Widget().Render(ctx("")) + "\n" +
		guestbook.Widget().Render(ctx("max=200")) + "\n" +
		tipjar.Widget().Render(ctx("amounts=1,5")) + "\n" +
		"---\n_Graduated Mode B realm — imports `croftkit`, `feed`, `guestbook`, and `tipjar` directly._\n"
}
