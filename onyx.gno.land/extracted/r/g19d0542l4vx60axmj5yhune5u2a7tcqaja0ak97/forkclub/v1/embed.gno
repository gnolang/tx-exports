package forkclub

import (
	"strings"

	"gno.land/p/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/policy/v0"
	"gno.land/p/nt/markdown/foreign/v0"

	"gno.land/r/g19d0542l4vx60axmj5yhune5u2a7tcqaja0ak97/forkclub/commons/v1"
)

// MaxEmbed caps how many threads an embed lists.
const MaxEmbed = 10

// Embed returns a discussion block for anchor, ready to append to another
// realm's Render output. It lists up to n threads through the anchor's open
// root lens and links to the full discussion. The block is wrapped in
// gnoweb's foreign-content sandbox, so it cannot alter the host page.
//
//	func Render(_ string) string {
//	    return "# My app\n\n...\n\n" + forkclub.Embed("gno.land/r/me/myapp", 5)
//	}
func Embed(anchor string, n int) string {
	if !validAnchor(anchor) {
		panic("invalid anchor")
	}
	return embed(anchorRoot(anchor), n)
}

// EmbedClub is Embed through a moderated lens: a club, or a fork of an
// anchor's root that the host app moderates.
func EmbedClub(clubID string, n int) string {
	return embed(mustClub(clubID), n)
}

func embed(c *Club, n int) string {
	if n <= 0 || n > MaxEmbed {
		n = MaxEmbed
	}
	shown, _, _ := threadPage(c, 0, n)

	var b strings.Builder
	_, threads, _ := commons.FamilyInfo(c.Family)
	b.WriteString("**Discussion** · " + plural(threads, "thread", "threads") + " · ")
	b.WriteString(link("Open in Fork Club", clubURL(c)) + " · ")
	b.WriteString(link("Start a thread", composeURL(c, 0, "")) + "\n\n")
	if len(shown) == 0 {
		b.WriteString("No threads yet.\n")
	}
	for _, j := range shown {
		line := "- " + link(title(j.Post), threadURL(c, j.Post.ID)) + " · " + authorLink(j.Post.Author) +
			" · " + plural(j.Post.ThreadSize, "reply", "replies")
		if j.Verdict == policy.Collapse {
			line += " · folded"
		}
		b.WriteString(line + "\n")
	}
	return foreign.ForeignWithLabel("Fork Club discussion", b.String())
}
