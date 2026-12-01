package tipboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// TipBoard is an on-chain tip board.
// Anyone can post a message, and anyone can tip a post's author with GNOT.
// Posts are ranked by total tips, and top authors appear on a leaderboard.
// The board renders fully in gnoweb — no frontend needed.

// Post is a single message on the board.
type PostItem struct {
	ID     int
	Author address
	Text   string
	Tips   int64 // total ugnot tipped to this post
}

var posts []PostItem
var nextID int = 1

const maxPostLen = 280
const tipDenom = "ugnot"

// Post creates a new post on the board and returns its ID.
func Post(cur realm, text string) int {
	text = strings.TrimSpace(text)
	if text == "" {
		panic("post text cannot be empty")
	}
	if len(text) > maxPostLen {
		panic("post text too long (max 280 chars)")
	}
	author := cur.Previous().Address()
	p := PostItem{ID: nextID, Author: author, Text: text, Tips: 0}
	posts = append(posts, p)
	nextID++
	return p.ID
}

// Tip tips the author of a post with the ugnot sent along with this call.
// The coins are forwarded straight to the author — the realm keeps nothing.
// Returns the post's new total tips (in ugnot).
func Tip(cur realm, postID int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only user calls accepted")
	}
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		panic("no coins sent — attach ugnot to tip")
	}
	var amount int64
	for _, c := range sent {
		if c.Denom != tipDenom {
			panic("only ugnot tips accepted")
		}
		if c.Amount <= 0 {
			panic("tip amount must be positive")
		}
		amount += c.Amount
	}
	idx := -1
	for i := range posts {
		if posts[i].ID == postID {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("post not found")
	}
	// Forward the tip to the author.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), posts[idx].Author, chain.NewCoins(chain.NewCoin(tipDenom, amount)))
	posts[idx].Tips += amount
	return posts[idx].Tips
}

// GetPost returns a post by ID. Returns zero Post if not found.
func GetPost(postID int) PostItem {
	for i := range posts {
		if posts[i].ID == postID {
			return posts[i]
		}
	}
	return PostItem{}
}

// PostCount returns the number of posts on the board.
func PostCount() int {
	return len(posts)
}

// TopPosts returns the IDs of the top n posts by tips (descending).
// If fewer than n posts exist, returns all of them.
func TopPosts(n int) []int {
	order := sortedIndices()
	if n > len(order) {
		n = len(order)
	}
	out := make([]int, n)
	for i := 0; i < n; i++ {
		out[i] = posts[order[i]].ID
	}
	return out
}

// sortedIndices returns post indices sorted by Tips descending (then ID ascending).
func sortedIndices() []int {
	n := len(posts)
	order := make([]int, n)
	for i := range order {
		order[i] = i
	}
	// Insertion sort — small n, deterministic, no stdlib dependency.
	for i := 1; i < n; i++ {
		j := i
		for j > 0 && (posts[order[j]].Tips > posts[order[j-1]].Tips ||
			(posts[order[j]].Tips == posts[order[j-1]].Tips && posts[order[j]].ID < posts[order[j-1]].ID)) {
			order[j], order[j-1] = order[j-1], order[j]
			j--
		}
	}
	return order
}

// leaderboardEntry aggregates tips per author.
type leaderboardEntry struct {
	author address
	total  int64
}

// topAuthors returns authors sorted by total tips received (descending).
func topAuthors() []leaderboardEntry {
	var entries []leaderboardEntry
	for i := range posts {
		if posts[i].Tips <= 0 {
			continue
		}
		found := -1
		for j := range entries {
			if entries[j].author == posts[i].Author {
				found = j
				break
			}
		}
		if found < 0 {
			entries = append(entries, leaderboardEntry{author: posts[i].Author, total: posts[i].Tips})
		} else {
			entries[found].total += posts[i].Tips
		}
	}
	// Insertion sort by total descending.
	for i := 1; i < len(entries); i++ {
		j := i
		for j > 0 && entries[j].total > entries[j-1].total {
			entries[j], entries[j-1] = entries[j-1], entries[j]
			j--
		}
	}
	return entries
}

// formatGNOT renders ugnot as a human-readable GNOT amount (6 decimals).
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	fracStr := strconv.Itoa(int(frac))
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	// Trim trailing zeros for a cleaner display.
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	if fracStr == "" {
		return strconv.Itoa(int(whole)) + " GNOT"
	}
	return strconv.Itoa(int(whole)) + "." + fracStr + " GNOT"
}

// Render displays the board in gnoweb as Markdown.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# TipBoard\n\n")
	b.WriteString("Post a message. Tip the ones you love with GNOT. The best rise to the top.\n\n")

	if len(posts) == 0 {
		b.WriteString("_No posts yet — be the first to post!_\n")
		return b.String()
	}

	// Leaderboard.
	leaders := topAuthors()
	if len(leaders) > 0 {
		b.WriteString("## 🏆 Top Authors\n\n")
		b.WriteString("| Rank | Author | Total tips |\n| --- | --- | --- |\n")
		for i, e := range leaders {
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + e.author.String() + "` | " + formatGNOT(e.total) + " |\n")
		}
		b.WriteString("\n")
	}

	// Posts ranked by tips.
	b.WriteString("## 📋 Posts (ranked by tips)\n\n")
	order := sortedIndices()
	for rank, idx := range order {
		p := posts[idx]
		b.WriteString("### #" + strconv.Itoa(p.ID) + " — " + formatGNOT(p.Tips) + " in tips\n\n")
		b.WriteString(p.Text + "\n\n")
		b.WriteString("Author: `" + p.Author.String() + "` · Rank #" + strconv.Itoa(rank+1) + "\n\n")
		b.WriteString("---\n\n")
	}
	return b.String()
}
