// Package tavern is an example realm with a Fork Club discussion embedded
// in its page. The whole integration is the Embed call in Render: the
// discussion is anchored to this realm's own path, so every app gets its
// own thread list without running a server.
package tavern

import (
	"chain/runtime/unsafe"

	forkclub "gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/v1"
)

// anchor is this realm's package path; discussions about the realm use it.
var anchor string

func init() {
	anchor = unsafe.CurrentRealm().PkgPath()
}

// Anchor returns the anchor this realm's discussion uses.
func Anchor() string {
	return anchor
}

// Render shows the tavern page with its discussion underneath.
func Render(_ string) string {
	return "# The Gnome Tavern\n\n" +
		"Pull up a stool. This page is a stand-in for any app on Gno.land; " +
		"the discussion below comes from Fork Club with one function call.\n\n" +
		"## Talk at the bar\n\n" +
		forkclub.Embed(anchor, 5)
}
