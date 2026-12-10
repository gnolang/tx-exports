// Package home is a personal home realm that shows its owner's Signpost
// card.
//
// gnoweb's /u/<name> page links to gno.land/r/<name>/home, which usually
// does not exist. Deploy this file there (under your username or your
// address) and that link opens your card, your links and the cheer, tip
// and guestbook actions, all served by Signpost:
//
//	gnokey maketx addpkg -pkgpath gno.land/r/<you>/home -pkgdir ./r/home ...
//
// Whoever deploys it owns it. Nothing here holds state besides the owner:
// edit your page on Signpost and your home updates by itself.
package home

import (
	"strings"

	"gno.land/r/g1fvkz2u3a3w7cfj24sn5rcz5nqd8gjdlfdu2z33/signpost/v1"
)

var owner address

func init(cur realm) {
	owner = cur.Previous().Address()
}

// Owner returns the address whose card this home shows.
func Owner() address { return owner }

func Render(_ string) string {
	if card := signpost.EmbedFor(owner); card != "" {
		return card
	}
	var b strings.Builder
	b.WriteString("# Home\n\n")
	b.WriteString("This is the home of `" + owner.String() + "`, who has no Signpost page yet.\n\n")
	b.WriteString("Owner: claim one with `Register` on Signpost and this page will show it.\n")
	return b.String()
}
