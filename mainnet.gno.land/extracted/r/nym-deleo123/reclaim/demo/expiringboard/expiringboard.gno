// Package expiringboard is a DEMO of Deposit Terms with expiry: posts expire
// after 24 hours, then their authors have a 24-hour grace period during which
// only they can delete them. After that, anyone may sweep expired posts and keep
// the refund as a cleanup reward — a rule shown to every author before posting.
package expiringboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-deleo123/reclaim/owned"
	"gno.land/p/nym-deleo123/reclaim/terms"
	"gno.land/r/nym-deleo123/reclaim/registry"
)

var board = owned.NewBoard(boardTerms(), 500)

func boardTerms() terms.Terms {
	t := terms.Fair()
	t.Expiry = terms.ExpiryFixed
	t.DefaultTTL = 24 * time.Hour
	t.GracePeriod = 24 * time.Hour
	t.SweepAllowed = true
	t.Notes = "Posts are temporary. Delete yours within 48 hours of posting to get your GNOT back."
	return t
}

// AddPost adds a post that expires in 24 hours.
func AddPost(cur realm, text string) string {
	return board.Post(cur.Previous().Address(), text)
}

// Release deletes your own post (any time, even after expiry) and refunds you.
func Release(cur realm, id string) {
	board.Store().Release(cur.Previous().Address(), id)
}

// Reclaim deletes up to max of your posts and refunds you.
func Reclaim(cur realm, max int) (int, int64) {
	return board.Store().ReleaseN(cur.Previous().Address(), max)
}

// Sweep removes up to max posts past expiry + grace. The sweeper receives the
// refund, exactly as the Deposit Terms disclosed.
func Sweep(cur realm, max int) int {
	return board.Store().Sweep(cur.Previous().Address(), max)
}

// RegisterWithReclaim registers this realm in the Reclaim registry.
func RegisterWithReclaim(cur realm) {
	registry.Register(cross(cur),
		"Expiring Board",
		"Temporary posts: 24h life, 24h owner-only grace, then disclosed cleanup reward.",
		board.Store().Terms(),
		func(user address, max int) (int, int64) { return board.Store().ReleaseN(user, max) },
		func(user address) (int, int64) {
			return board.Store().CountOwnedBy(user), board.Store().EstimatedBytes(user)
		},
	)
}

// Mine returns how many posts and estimated bytes user holds.
func Mine(user address) (int, int64) {
	return board.Store().CountOwnedBy(user), board.Store().EstimatedBytes(user)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Expiring Board (demo)\n\n")
	b.WriteString(board.Store().Terms().Card() + "\n")
	b.WriteString("[Post](/r/nym-deleo123/reclaim/demo/expiringboard$help&func=AddPost) · [Delete my post](/r/nym-deleo123/reclaim/demo/expiringboard$help&func=Release) · ")
	b.WriteString("[Reclaim all mine](/r/nym-deleo123/reclaim/demo/expiringboard$help&func=Reclaim&max=50) · [Sweep expired](/r/nym-deleo123/reclaim/demo/expiringboard$help&func=Sweep&max=20)\n\n")
	b.WriteString("**" + strconv.Itoa(board.Store().Size()) + " posts**\n\n")
	b.WriteString(board.Render(0, 50, time.Now()))
	return b.String()
}
