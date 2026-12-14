// Package fairbook is the same guestbook as unfairbook, built on
// p/reclaim/owned. Moderators can hide spam but can't take your deposit.
// Only you can delete your post, so only you get your GNOT back.
package fairbook

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-deleo123/reclaim/owned"
	"gno.land/p/nym-deleo123/reclaim/terms"
	"gno.land/r/nym-deleo123/reclaim/registry"
)

var (
	board      = owned.NewBoard(terms.Fair(), 2000)
	moderators = avl.NewTree()
)

// AddPost adds a post. You pay the deposit and you own the post.
func AddPost(cur realm, text string) string {
	return board.Post(cur.Previous().Address(), text)
}

// Release deletes your own post. You sign, so you get the deposit back.
func Release(cur realm, id string) {
	board.Store().Release(cur.Previous().Address(), id)
}

// Reclaim deletes up to max of your posts and refunds you.
func Reclaim(cur realm, max int) (int, int64) {
	return board.Store().ReleaseN(cur.Previous().Address(), max)
}

// BecomeModerator makes the caller a moderator. (Demo only — try it: you still can't take anyone's deposit.)
func BecomeModerator(cur realm) {
	moderators.Set(cur.Previous().Address().String(), true)
}

// Hide hides a post. The bytes (and the author's deposit) stay; only the author can release them.
func Hide(cur realm, id, reason string) {
	caller := cur.Previous().Address()
	if !moderators.Has(caller.String()) {
		panic("fairbook: not a moderator")
	}
	board.Store().Hide(caller, id, reason)
}

// RegisterWithReclaim registers this realm in the Reclaim registry. Anyone may
// call it; it is idempotent.
func RegisterWithReclaim(cur realm) {
	registry.Register(cross(cur),
		"Fairbook",
		"A guestbook where moderators can hide posts but only authors can delete them.",
		board.Store().Terms(),
		func(user address, max int) (int, int64) { return board.Store().ReleaseN(user, max) },
		func(user address) (int, int64) {
			return board.Store().CountOwnedBy(user), board.Store().EstimatedBytes(user)
		},
	)
}

// Mine returns the caller-facing summary for an address (vm/qeval).
func Mine(user address) (int, int64) {
	return board.Store().CountOwnedBy(user), board.Store().EstimatedBytes(user)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Fairbook (demo)\n\n")
	b.WriteString(board.Store().Terms().Card() + "\n")
	b.WriteString("[Post](/r/nym-deleo123/reclaim/demo/fairbook$help&func=AddPost) · [Delete my post](/r/nym-deleo123/reclaim/demo/fairbook$help&func=Release) · ")
	b.WriteString("[Reclaim all mine](/r/nym-deleo123/reclaim/demo/fairbook$help&func=Reclaim&max=50) · [Become a moderator](/r/nym-deleo123/reclaim/demo/fairbook$help&func=BecomeModerator) · [Hide](/r/nym-deleo123/reclaim/demo/fairbook$help&func=Hide)\n\n")
	b.WriteString("Compare with [Unfairbook](/r/nym-deleo123/reclaim/demo/unfairbook).\n\n")
	b.WriteString(board.Render(0, 50, time.Now()))
	return b.String()
}
