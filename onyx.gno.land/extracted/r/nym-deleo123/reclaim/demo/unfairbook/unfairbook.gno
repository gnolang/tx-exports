// Package unfairbook is a DEMO of the refund-capture problem. It is a normal
// guestbook with a "moderator delete" button — the way most realms are written
// today. When a moderator deletes your post, the moderator signs the transaction
// that frees your bytes, so the chain sends YOUR deposit to the MODERATOR.
//
// For the demo, anyone can become a moderator (BecomeModerator). Don't copy this.
package unfairbook

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/owned"
)

type Post struct {
	ID      string
	Author  address
	Text    string
	Created time.Time
}

var (
	posts      = avl.NewTree() // id -> *Post
	moderators = avl.NewTree() // address -> true
	nextID     int
)

// Post adds a post. The signer pays the storage deposit.
func AddPost(cur realm, text string) string {
	text = strings.TrimSpace(text)
	if text == "" || len(text) > 2000 {
		panic("unfairbook: post must be 1-2000 bytes")
	}
	author := cur.Previous().Address()
	nextID++
	id := strconv.Itoa(nextID)
	for len(id) < 7 {
		id = "0" + id
	}
	posts.Set(id, &Post{ID: id, Author: author, Text: text, Created: time.Now()})
	chain.Emit("PostAdded", "id", id, "author", author.String())
	return id
}

// BecomeModerator makes the caller a moderator. (Demo only!)
func BecomeModerator(cur realm) {
	moderators.Set(cur.Previous().Address().String(), true)
}

// ModeratorDelete deletes ANY post. The moderator signs, so the moderator
// receives the refund for bytes the author paid for. This is refund capture.
func ModeratorDelete(cur realm, id string) {
	caller := cur.Previous().Address()
	if !moderators.Has(caller.String()) {
		panic("unfairbook: not a moderator")
	}
	v, ok := posts.Remove(id)
	if !ok {
		panic("unfairbook: no such post")
	}
	p := v.(*Post)
	chain.Emit("PostDeleted", "id", id, "author", p.Author.String(), "by", caller.String())
}

// Note: there is deliberately no way for authors to delete their own posts.

// Count returns the number of posts.
func Count() int { return posts.Size() }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Unfairbook (demo)\n\n")
	b.WriteString("> ⚠ **This guestbook is unfair on purpose.** You pay a storage deposit when you post. ")
	b.WriteString("Only moderators can delete posts, and whoever deletes a post receives its deposit. ")
	b.WriteString("You can never delete your own post. Compare with [Fairbook](/r/nym-deleo123/reclaim/demo/fairbook).\n\n")
	b.WriteString("[Post](/r/nym-deleo123/reclaim/demo/unfairbook$help&func=AddPost) · [Become a moderator](/r/nym-deleo123/reclaim/demo/unfairbook$help&func=BecomeModerator) · [Moderator delete](/r/nym-deleo123/reclaim/demo/unfairbook$help&func=ModeratorDelete)\n\n")
	b.WriteString("**" + strconv.Itoa(posts.Size()) + " posts**\n\n")
	n := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Post)
		b.WriteString("#### #" + p.ID + " · " + owned.ShortAddr(p.Author) + "\n\n" + owned.Escape(p.Text) + "\n\n")
		n++
		return n >= 50
	})
	return b.String()
}
