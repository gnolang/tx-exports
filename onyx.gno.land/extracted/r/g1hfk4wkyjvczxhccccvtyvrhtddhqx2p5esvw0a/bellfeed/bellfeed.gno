// Package bellfeed is a Belfry demo realm that publishes its notices through
// gno.land/p/…/feed. A watcher that knows the feed convention reads exact
// items through FeedSince instead of diffing rendered lines.
package bellfeed

import (
	"strings"

	"gno.land/p/g1hfk4wkyjvczxhccccvtyvrhtddhqx2p5esvw0a/feed"
)

var notices = feed.New()

// Post publishes a notice. Anyone may call it; the feed validates lengths.
func Post(cur realm, title, body string) int {
	return notices.Add(title, body).ID
}

// FeedSince is the feed convention: items with an id greater than after,
// oldest first, at most 50 (see the feed package).
func FeedSince(after int) string {
	return notices.Encode(after, 50)
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Bell feed\n\n")
	b.WriteString("A Belfry demo realm. Its notices are published as exact items through the `feed` package, so a ping names the item that was added.\n\n")
	b.WriteString("## Notices\n\n")
	b.WriteString(notices.Render(20))
	return b.String()
}
