// Package snug is a demo consumer of Hireling: a public board, like the snug
// of a pub (the small room for regulars), where only addresses with a trust
// score of at least MinScore can post.
package snug

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/r/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

const (
	// MinScore is the minimum Hireling trust score needed to post (issue #9).
	MinScore int64 = 50
	// MaxPost is the maximum post length in bytes (issue #9).
	MaxPost = 280
	// maxShown is how many posts Render lists.
	maxShown = 20
	// hirelingURL is the gnoweb path of the Hireling realm this board checks.
	hirelingURL = "/r/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// post is one board entry. Score is the author's score at posting time.
type post struct {
	ID     string
	Author address
	Text   string
	Score  int64
	At     int64
}

var (
	posts  avl.Tree // seqid string -> *post
	nextID seqid.ID
)

// Post adds text to the board. The caller needs a Hireling trust score of at
// least MinScore.
func Post(cur realm, text string) {
	author := cur.Previous().Address()

	// Validate first, mutate after.
	if !unsafe.OriginSend().IsZero() {
		panic("snug: unexpected send")
	}
	if len(text) == 0 {
		panic("snug: empty post")
	}
	if len(text) > MaxPost {
		panic("snug: post too long")
	}
	// The one-line gate this demo exists to show.
	if !hireling.IsTrusted(author, MinScore) {
		// Wallets show this before the user signs, so it says the score and
		// what to do (#108).
		// The message keeps the "snug: trust score too low" prefix of
		// docs/interface.md and adds the score and the way in.
		panic("snug: trust score too low: " + strconv.FormatInt(hireling.TrustScore(author), 10) + " of " +
			strconv.FormatInt(MinScore, 10) + "; add stake or get vouches on Hireling")
	}
	score := hireling.TrustScore(author) // stored for display only

	id := nextID.Next().String()
	posts.Set(id, &post{
		ID:     id,
		Author: author,
		Text:   text,
		Score:  score,
		At:     time.Now().Unix(),
	})
	chain.Emit("Posted", "id", id, "author", author.String())
}

// Render lists the newest posts first, at most 20, with user text escaped.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# The Snug\n\n")
	b.WriteString("Only addresses with a Hireling trust score of at least " +
		strconv.FormatInt(MinScore, 10) + " can post. The whole gate is one line: `hireling.IsTrusted(caller, " +
		strconv.FormatInt(MinScore, 10) + ")`.\n\n")
	b.WriteString("<gno-button href=\"" + txlink.Call("Post") + "\" label=\"Post\" variant=\"info\" />\n\n")
	b.WriteString("In Adena, click ✏️ next to **text** and write your post, at most " + strconv.Itoa(MaxPost) + " bytes.\n\n")
	b.WriteString("No score yet? It comes from GNOT locked on [Hireling](" + hirelingURL + "): become a member there, " +
		"add stake or get vouches. Your score is on your profile page: `" + hirelingURL + ":agent/<your address>`.\n\n")
	if posts.Size() == 0 {
		b.WriteString("No posts yet.\n")
		return b.String()
	}
	shown := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*post)
		b.WriteString("- " + shortAddr(p.Author) + " (score " +
			strconv.FormatInt(p.Score, 10) + "): " + escape(p.Text) + "\n")
		shown++
		return shown >= maxShown
	})
	return b.String()
}

// shortAddr keeps the first 8 and last 4 characters of an address.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + ".." + s[len(s)-4:]
}

// escape makes user text safe for one markdown line: line breaks become
// spaces, then markdown and HTML specials are neutralised.
func escape(s string) string {
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = sanitize.InlineText(s)
	return strings.ReplaceAll(s, "|", `\|`)
}
